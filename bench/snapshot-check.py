"""Guarded, isolated browser snapshot check (never attempts a 100k monolithic JSON)."""
from pathlib import Path
from subprocess import Popen
from http.server import ThreadingHTTPServer, SimpleHTTPRequestHandler
from functools import partial
from threading import Thread
import argparse, os, sys, json, time, hashlib, platform
import psutil

def worker(count, mode, path):
    from playwright.sync_api import sync_playwright
    with ThreadingHTTPServer(('127.0.0.1',0),partial(SimpleHTTPRequestHandler,directory='web')) as server, sync_playwright() as pw:
        Thread(target=server.serve_forever,daemon=True).start()
        browser=pw.chromium.launch(executable_path=os.getenv('CHROME_PATH'))
        page=browser.new_page()
        page.goto(f'http://127.0.0.1:{server.server_port}/engine.js')
        data=page.evaluate(Path('bench/snapshot-roundtrip.js').read_text('utf8'),{'count':count,'mode':mode})
        data.update(browser=browser.version,platform=platform.platform(),wasm=hashlib.sha256(Path('web/engine.wasm').read_bytes()).hexdigest())
        browser.close()
        server.shutdown()
    path.write_text(json.dumps(data,indent=2)+'\n','utf8')

def supervise(args):
    start_min_gib = 3 if args.count<=1000 else 5
    floor_gib = 1.75 if args.count<=1000 else 3
    available=psutil.virtual_memory().available
    out=Path('bench')/f'snapshot-{args.count}-{args.mode}.json'
    if available<start_min_gib*2**30:
        report={'status':'skipped-insufficient-memory','count':args.count,'mode':args.mode,
                'availableBytesAtStart':available,'requiredAvailableBytes':int(start_min_gib*2**30)}
        out.write_text(json.dumps(report,indent=2)+'\n','utf8');print(report);return 2
    tmp=out.with_suffix('.worker.tmp')
    if tmp.exists(): raise RuntimeError('previous worker report exists; inspect before retry')
    process=Popen([sys.executable,__file__,'--count',str(args.count),'--mode',args.mode,'--worker',str(tmp)])
    root=psutil.Process(process.pid)
    peak_tree_rss=0;min_available=available
    started=time.monotonic();status='running'
    while process.poll() is None:
        now=psutil.virtual_memory().available
        min_available=min(min_available,now)
        try:
            owned=[root,*root.children(recursive=True)]
        except psutil.NoSuchProcess:
            owned=[]
        rss=0
        for p in owned:
            try: rss += p.memory_info().rss
            except (psutil.NoSuchProcess,psutil.AccessDenied): pass
        peak_tree_rss=max(peak_tree_rss,rss)
        if now<floor_gib*2**30 or time.monotonic()-started>180:
            status='aborted-resource-guard'
            # Only children and root of the exact worker started above.
            for p in reversed(owned):
                try:p.terminate()
                except psutil.NoSuchProcess:pass
            _,alive=psutil.wait_procs(owned,timeout=3)
            for p in alive:
                try:p.kill()
                except psutil.NoSuchProcess:pass
            process.wait(timeout=10)
            break
        time.sleep(.2)
    if status=='running': status='pass' if process.returncode==0 and tmp.exists() else 'worker-failed'
    report=json.loads(tmp.read_text('utf8')) if tmp.exists() and status=='pass' else {'count':args.count,'mode':args.mode}
    report.update(status=status,availableBytesAtStart=available,minAvailableBytes=min_available,
        peakSampledProcessTreeRssBytes=peak_tree_rss,memoryNotes='RSS sum includes worker and children; shared pages may be counted more than once. WASM memoryBytes is linear-memory capacity, not process RSS.')
    out.write_text(json.dumps(report,indent=2)+'\n','utf8')
    if tmp.exists():tmp.unlink()
    print(json.dumps(report,indent=2))
    return 0 if status=='pass' else 2

if __name__=='__main__':
    p=argparse.ArgumentParser()
    p.add_argument('--count',type=int,choices=[1000,10000],default=1000)
    p.add_argument('--mode',choices=['fresh','populated'],required=True)
    p.add_argument('--worker',type=Path,help=argparse.SUPPRESS)
    args=p.parse_args()
    if args.worker:worker(args.count,args.mode,args.worker)
    else:sys.exit(supervise(args))

