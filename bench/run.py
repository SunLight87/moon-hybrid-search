"""Run at repo root after building web/engine.wasm. Report WASM linear memory, not process RSS."""
from http.server import ThreadingHTTPServer, SimpleHTTPRequestHandler
from functools import partial
from threading import Thread
from pathlib import Path
from playwright.sync_api import sync_playwright
import os, json, sys, platform, hashlib, subprocess

label = sys.argv[1]
count = int(sys.argv[2]) if len(sys.argv)>2 else 10000
assert count in (10000,100000)
with ThreadingHTTPServer(('127.0.0.1',0),partial(SimpleHTTPRequestHandler,directory='web')) as server, sync_playwright() as pw:
    Thread(target=server.serve_forever,daemon=True).start()
    browser = pw.chromium.launch(executable_path=os.getenv('CHROME_PATH'))
    page=browser.new_page()
    artifact=Path(os.getenv('BENCH_WASM','web/engine.wasm')).resolve()
    if 'BENCH_WASM' in os.environ:
        page.route('**/engine.js', lambda route: route.fulfill(path=str(artifact.with_suffix('.js')),content_type='text/javascript'))
        page.route('**/engine.wasm', lambda route: route.fulfill(path=str(artifact),content_type='application/wasm'))
    page.on('console',lambda msg: print(msg.text,flush=True))
    page.goto(f'http://127.0.0.1:{server.server_port}/engine.js')
    data = page.evaluate(Path('bench/workload.js').read_text('utf8'),dict(count=count,rounds=100 if count==10000 else 20))
    data.update(browser=browser.version,platform=platform.platform(),cpu=platform.processor(),
                moon=subprocess.check_output(['moon','version'],text=True).strip(),
                wasm=hashlib.sha256(artifact.read_bytes()).hexdigest())
    Path(f'bench/{label}.json').write_text(json.dumps(data,indent=2)+'\n','utf8')
    print({k:v['p95'] for k,v in data['queries'].items()},data['searchBytes'])
    browser.close()
    server.shutdown()
