"""Exercise the real Sparkle install/relaunch with two disposable Mac app bundles."""
from pathlib import Path
from http.server import ThreadingHTTPServer, SimpleHTTPRequestHandler
from functools import partial
import os, plistlib, subprocess, tempfile, threading, uuid, time

here = Path(__file__).resolve().parent
framework = here.parents[1] / 'dist/Sparkle-2.11.1'
run = lambda *args, **kwargs: subprocess.run(args, check=True, **kwargs)

apps = Path.home() / "Applications"
apps.mkdir(exist_ok=True)
with tempfile.TemporaryDirectory(prefix='proxy-update-', dir=apps) as temp:
    root = Path(temp)
    web = root / "web"
    web.mkdir()
    server = ThreadingHTTPServer(('127.0.0.1', 0), partial(SimpleHTTPRequestHandler, directory=str(web)))
    prefix = f'http://127.0.0.1:{server.server_port}/'
    threading.Thread(target=server.serve_forever, daemon=True).start()
    # Disposable key goes only through subprocess pipes.
    private, public = subprocess.check_output(['swift', '-e', '''
import Foundation
import CryptoKit
let key = Curve25519.Signing.PrivateKey()
print(key.rawRepresentation.base64EncodedString())
print(key.publicKey.rawRepresentation.base64EncodedString())
''']).splitlines()
    app = root / 'Proxy Update Test.app'
    mac = app / 'Contents/MacOS'
    mac.mkdir(parents=True)
    (app / 'Contents/Resources').mkdir()
    (app / 'Contents/Frameworks').mkdir()
    run('ditto', framework/'Sparkle.framework', app/'Contents/Frameworks/Sparkle.framework')
    stub = root / 'Stub.swift'
    stub.write_text('''
import AppKit
enum Monitor { static let activeChanges = 0 }
@main final class Stub: NSObject, NSApplicationDelegate {
    var updates: Updates?
    static func main() {
        let delegate = Stub()
        NSApplication.shared.delegate = delegate
        withExtendedLifetime(delegate) { NSApplication.shared.run() }
    }
    func applicationDidFinishLaunching(_ notification: Notification) {
        let build = Bundle.main.object(forInfoDictionaryKey: "CFBundleVersion") as! String
        let marker = Bundle.main.bundleURL.deletingLastPathComponent().appendingPathComponent("started-" + build)
        try! Data().write(to: marker)
        if build == "2" { NSApp.terminate(nil) }
        else { updates = Updates() }
    }
}
''')
    run('swiftc','-target', os.uname().machine + '-apple-macos13.0','-parse-as-library','-F',framework,'-framework','Sparkle','-Xlinker','-rpath','-Xlinker','@executable_path/../Frameworks',stub,here/'Updates.swift','-o',mac/'Stub')
    bundle = 'ai.minbot.update-test.' + uuid.uuid4().hex
    def prepare(build):
        info = dict(CFBundleIdentifier=bundle, CFBundleName='Proxy Update Test', CFBundleExecutable='Stub',
                    CFBundlePackageType='APPL', CFBundleShortVersionString='1.0.'+str(build),
                    CFBundleVersion=str(build), LSMinimumSystemVersion='13.0', LSUIElement=True,
                    SUFeedURL=prefix+'appcast.xml', SUPublicEDKey=public.decode(),
                    SUVerifyUpdateBeforeExtraction=True, SURequireSignedFeed=True, SURequireFeedBundleIdentifier=True,
                    SUAutomaticallyUpdate=True, SUEnableAutomaticChecks=True,
                    NSAppTransportSecurity=dict(NSAllowsLocalNetworking=True))
        (app/'Contents/Info.plist').write_bytes(plistlib.dumps(info))
        run('codesign','--force','--sign','-',app)
    prepare(2)
    run('hdiutil','create','-quiet','-srcfolder',app,'-volname','Proxy Update Test','-format','UDZO',web/'test.dmg')
    run(framework/'bin/generate_appcast','--ed-key-file','-','--download-url-prefix',prefix,web,input=private+b'\n')
    run(framework/'bin/sign_update','--ed-key-file','-','--verify',web/'appcast.xml',input=private+b'\n')
    tampered = root / 'tampered.xml'
    tampered.write_bytes((web/'appcast.xml').read_bytes().replace(b'test.dmg', b'evil.dmg'))
    result = subprocess.run([framework/'bin/sign_update', '--ed-key-file', '-', '--verify', tampered],
                            input=private+b'\n', capture_output=True)
    if result.returncode == 0:
        raise RuntimeError('Modified appcast passed verification')
    prepare(1)
    process = subprocess.Popen([mac/'Stub'])
    try:
        for _ in range(120):
            if (root/'started-2').exists():
                assert (root/'started-1').exists()
                assert plistlib.loads((app/'Contents/Info.plist').read_bytes())['CFBundleVersion']=='2'
                print('Automatic upgrade and relaunch succeeded')
                break
            time.sleep(1)
        else:
            raise RuntimeError('Update did not relaunch build 2')
    finally:
        if process.poll() is None:
            process.terminate()
            process.wait(timeout=10)
        server.shutdown()
