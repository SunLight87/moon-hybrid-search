"""Exercise the actual browser/wasm path, including a late model response."""
from pathlib import Path
from playwright.sync_api import sync_playwright, expect
from subprocess import Popen, PIPE
import sys, os, json

out = Path('_build/preview')
out.mkdir(exist_ok=True, parents=True)
live = '--embed' in sys.argv
args = [sys.executable,'-B','scripts/serve.py','--port','0'] + (['--embed'] if live else [])
server = Popen(args,stdout=PIPE,text=True)
try:
    url = server.stdout.readline().strip()
    assert url.startswith('http://127.0.0.1:')
    with sync_playwright() as pw:
        browser = pw.chromium.launch(executable_path=os.getenv('CHROME_PATH'))
        p = browser.new_page(viewport={'width':1440,'height':900})
        p.set_default_timeout(6000)
        errors = []
        p.on('pageerror',lambda error:errors.append(str(error)))
        p.goto(url)
        find = p.locator
        go = find('#searchButton')
        def check_results():
            for lane in ['bm25','vector','hybrid']:
                expect(find('#'+lane+'Results .result-item').first).to_be_visible()
            expect(find('#contextOutput .context-snippet').first).to_be_visible()
        check_results()
        initial = find('#hybridResults').inner_text()
        for width,height in [(1440,900),(390,844),(1120,800),(768,1024)]:
            p.set_viewport_size({'width':width,'height':height})
            p.evaluate('window.scrollTo(0,0)')
            p.screenshot(path=out/f'top-{width}.png')
            assert p.evaluate('document.documentElement.scrollWidth<=innerWidth'),width
            p.evaluate('window.scrollTo(0,document.body.scrollHeight)')
            p.screenshot(path=out/f'end-{width}.png')
        p.set_viewport_size({'width':1440,'height':900})
        with p.expect_download() as file:
            find('#exportSnapshotButton').click()
        snapshot = file.value.path()
        assert len(json.loads(snapshot.read_text('utf8'))['documents'])==12
        find('#snapshotFile').set_input_files(snapshot)
        expect(find('#runStatus')).to_contain_text('已恢复')
        go.click()
        check_results()
        assert initial==find('#hybridResults').inner_text()
        find('#snapshotFile').set_input_files({'name':'bad.json','mimeType':'application/json','buffer':b'{'})
        expect(find('#runStatus')).to_contain_text('失败')
        # The demo's fixed query vectors are only compatible with unchanged text/vector pairs.
        altered = json.loads(snapshot.read_text('utf8'))
        altered['documents'][0]['text'] += ' maliciously changed'
        find('#snapshotFile').set_input_files({'name':'changed-text.json','mimeType':'application/json',
                                               'buffer':json.dumps(altered).encode('utf8')})
        expect(find('#runStatus')).to_contain_text('失败')
        go.click()
        check_results()
        assert initial == find('#hybridResults').inner_text()
        duplicate = json.loads(snapshot.read_text('utf8'))
        duplicate['documents'][1] = duplicate['documents'][0]
        find('#snapshotFile').set_input_files({'name':'duplicate-id.json','mimeType':'application/json',
                                               'buffer':json.dumps(duplicate).encode('utf8')})
        expect(find('#runStatus')).to_contain_text('失败')
        go.click()
        check_results()
        assert initial == find('#hybridResults').inner_text()
        find('#topicFilter').select_option('账户安全')
        go.click()
        expect(find('#vectorResults .result-item')).to_have_count(3)
        find('#topicFilter').select_option('')
        find('#queryInput').fill('登录密码')
        expect(find('#vectorResults .result-item')).to_have_count(0)
        go.click()
        expect(find('#resultSummary')).to_contain_text('BM25')
        expect(find('#bm25Results .result-item').first).to_be_visible()
        find('#enableEmbed').check()
        go.click()
        if live:
            check_results()
        else:
            expect(find('#resultSummary')).to_contain_text('BM25')
        pending = []
        p.route('**/embed',lambda route:pending.append(route))
        find('#queryInput').fill('旧查询')
        with p.expect_request('**/embed'):
            go.click()
        find('#queryInput').fill('新查询')
        find('#presetSelect').select_option('1')
        go.click()
        check_results()
        before = find('#hybridResults').inner_text()
        assert pending
        demo = json.loads(Path('web/demo.json').read_text('utf8'))
        pending[0].fulfill(json={'model':demo['model'],'vector':demo['queries'][0]['vector']})
        p.evaluate('new Promise(done=>requestAnimationFrame(()=>requestAnimationFrame(done)))')
        assert before==find('#hybridResults').inner_text()
        assert not errors,errors
        browser.close()
        print('Browser checks passed, live model:', live)
finally:
    server.terminate()
    server.wait()
