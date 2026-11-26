#!/usr/bin/env python3
"""Personal development coordinator. Provider keys are read only from its dedicated env file."""
import sys
from pathlib import Path
sys.path.insert(0, str(Path(__file__).parent/'.deps'))

import argparse
import base64
import datetime
import fcntl
import hashlib
import hmac
import ipaddress
import json
import os
import re
import secrets
import ssl
import threading
import time
import urllib.parse
from http.server import BaseHTTPRequestHandler, ThreadingHTTPServer

from cryptography import x509
from cryptography.hazmat.primitives import hashes, serialization
from cryptography.hazmat.primitives.asymmetric import rsa
from cryptography.x509.oid import NameOID, ExtendedKeyUsageOID
from contract import Failure, STYLE_DIGEST, canonical, require
from engine import Engine, atomic
from provider import OpenAIProvider


def initialize(root, hostname, port):
    root = Path(root); root.mkdir(parents=True, exist_ok=True, mode=0o700)
    connection_file = root/'connection.homescene-generator'
    if connection_file.exists():
        connection = json.loads(connection_file.read_bytes())
    else:
        if not re.fullmatch(r'[A-Za-z0-9.-]{1,100}', hostname):
            raise ValueError('Invalid development hostname')
        key = rsa.generate_private_key(public_exponent=65537, key_size=2048)
        subject = x509.Name([x509.NameAttribute(NameOID.COMMON_NAME, hostname)])
        names = [x509.DNSName(hostname), x509.DNSName('localhost'), x509.IPAddress(ipaddress.ip_address('127.0.0.1'))]
        now = datetime.datetime.now(datetime.timezone.utc)
        cert = (x509.CertificateBuilder().subject_name(subject).issuer_name(subject).public_key(key.public_key())
                .serial_number(x509.random_serial_number()).not_valid_before(now-datetime.timedelta(minutes=5))
                .not_valid_after(now+datetime.timedelta(days=365)).add_extension(x509.SubjectAlternativeName(names), critical=False)
                .add_extension(x509.BasicConstraints(ca=False, path_length=None), critical=True)
                .add_extension(x509.ExtendedKeyUsage([ExtendedKeyUsageOID.SERVER_AUTH]), critical=False)
                .add_extension(x509.KeyUsage(digital_signature=True, content_commitment=False, key_encipherment=True,
                                            data_encipherment=False, key_agreement=False, key_cert_sign=False,
                                            crl_sign=False, encipher_only=False, decipher_only=False), critical=True)
                .sign(key, hashes.SHA256()))
        atomic(root/'server.key', key.private_bytes(serialization.Encoding.PEM, serialization.PrivateFormat.PKCS8, serialization.NoEncryption()))
        atomic(root/'server.crt', cert.public_bytes(serialization.Encoding.PEM))
        connection = {'version': 1, 'url': f'https://{hostname}:{port}',
                      'certificatePin': hashlib.sha256(cert.public_bytes(serialization.Encoding.DER)).hexdigest(),
                      'token': secrets.token_hex(32)}
        atomic(connection_file, canonical(connection))
    # The QR contains only this coordinator's device credential, never an OpenAI key.
    try:
        import qrcode
        code = 'homescene-generator://connect?data='+base64.urlsafe_b64encode(canonical(connection)).decode().rstrip('=')
        image = qrcode.make(code); image.save(root/'connection.png'); os.chmod(root/'connection.png', 0o600)
    except ImportError:
        pass
    return connection


def load_environment(path):
    if not path.exists():
        return {}
    if path.is_symlink() or path.stat().st_mode & 0o077:
        raise ValueError('The dedicated env file must be a private regular file (0600)')
    result = {}
    for line in path.read_text().splitlines():
        if not line.strip() or line.lstrip().startswith('#'):
            continue
        key, value = line.split('=', 1)
        result[key.strip()] = value.strip().strip('"\'')
    return result


class CoordinatorHTTPServer(ThreadingHTTPServer):
    daemon_threads = True
    request_queue_size = 8
    def __init__(self, address, engine, token):
        self.engine, self.token = engine, token
        super().__init__(address, Handler)


class Handler(BaseHTTPRequestHandler):
    server_version = 'HomeSceneCoordinator/1'

    def log_message(self, *_):
        pass

    def reply(self, value, status=200, content_type='application/json'):
        data = canonical(value) if content_type == 'application/json' and not isinstance(value,bytes) else value
        self.send_response(status); self.send_header('Content-Type', content_type)
        self.send_header('Content-Length', str(len(data))); self.send_header('Cache-Control', 'no-store')
        self.end_headers(); self.wfile.write(data)

    def body(self, maximum):
        if self.headers.get('Transfer-Encoding'):
            raise Failure('invalid_input', '不支持此传输编码。')
        length = int(self.headers.get('Content-Length', '-1'))
        if not 0 <= length <= maximum:
            raise Failure('too_large', '资料体积超出限制。', 413)
        data = self.rfile.read(length)
        if len(data) != length:
            raise Failure('invalid_input', '资料未传完整。')
        return data

    def dispatch(self):
        self.connection.settimeout(45)
        if not hmac.compare_digest(self.headers.get('Authorization', ''), 'Bearer '+self.server.token):
            raise Failure('unauthorized', '生成服务连接凭证无效，请重新连接。', 401)
        path = urllib.parse.urlsplit(self.path)
        if path.query or path.fragment:
            raise Failure('not_found', '接口不存在。', 404)
        parts = path.path.strip('/').split('/')
        engine = self.server.engine
        if parts == ['v1', 'capabilities'] and self.command == 'GET':
            self.reply({**engine.capability(), 'version': 1, 'styleDigest': STYLE_DIGEST,
                        'deployment': 'personal-development'}); return
        if parts == ['v1', 'estimates'] and self.command == 'POST':
            # Counts plus up to 240 source-record fingerprints, no JPEGs/poses.
            self.reply(engine.estimate(json.loads(self.body(64_000)))); return
        if parts == ['v1', 'jobs'] and self.command == 'POST':
            self.reply(engine.create(json.loads(self.body(20_000_000)))); return
        if len(parts)>=3 and parts[:2]==['v1','models']:
            require(engine.model_worker is not None,'三维导出尚未配置。')
            worker=engine.model_worker;model=parts[2]
            if not worker.state_path(model).is_file():raise Failure('not_found','没有找到此三维任务。',404)
            if len(parts)==3 and self.command=='GET':self.reply(worker.public_status(model));return
            if len(parts)==4 and parts[3]=='cancel' and self.command=='POST':
                require(json.loads(self.body(8000))=={'explicitCancellation':True})
                worker.cancel(model);self.reply(worker.public_status(model));return
            if len(parts)==4 and parts[3] in ('manifest.json','model.usdz','model.glb','preview.png') and self.command=='GET':
                self.reply(worker.artifact(model,parts[3]),content_type='application/json' if parts[3]=='manifest.json' else 'image/png' if parts[3]=='preview.png' else 'application/octet-stream');return
        if len(parts) >= 3 and parts[:2] == ['v1', 'jobs']:
            job = parts[2]
            if len(parts) == 3 and self.command == 'GET':
                self.reply(engine.status(job)); return
            if len(parts)==4 and parts[3]=='resume-local-render' and self.command=='POST':
                require(json.loads(self.body(1000))=={'localOnly':True})
                self.reply(engine.resume_local_render(job));return
            if len(parts)==4 and parts[3]=='analyze-furniture' and self.command=='POST':
                require(json.loads(self.body(1000))=={'localOnly':True})
                self.reply(engine.analyze_local_inputs(job));return
            if len(parts)==4 and parts[3]=='furniture-analysis.json' and self.command=='GET':
                self.reply(engine.local_furniture_summary(job));return
            if len(parts) == 5 and parts[3] == 'photos' and self.command == 'PUT':
                self.reply(engine.put_photo(job, parts[4], self.body(6_000_000))); return
            if len(parts) == 4 and self.command == 'POST':
                body = json.loads(self.body(8000))
                if parts[3] == 'commit':
                    self.reply(engine.commit(job)); return
                if parts[3] == 'cancel':
                    self.reply(engine.cancel(job)); return
                if parts[3] == 'approval':
                    self.reply(engine.approve(job, body)); return
                if parts[3]=='models':
                    require(engine.model_worker is not None and set(body)=={'id','approvalID','explicitGeneration'} and body['explicitGeneration'] is True,
                            '请先明确确认二维方案，再开始三维导出。')
                    model=engine.model_worker.create(job,body['approvalID'],job_id=body['id'])
                    self.reply(engine.model_worker.public_status(model['id']));return
            if len(parts) == 4 and self.command == 'GET' and parts[3] in ['preview.png', 'design.json','review.png','appearance-review.png']:
                self.reply(engine.artifact(job, parts[3]), content_type='image/png' if parts[3].endswith('.png') else 'application/octet-stream'); return
            if len(parts) == 4 and parts[3] == 'plan-preview.png' and self.command == 'GET':
                self.reply(engine.plan_preview(job), content_type='image/png'); return
        raise Failure('not_found', '接口不存在。', 404)

    def handle_request(self):
        try:
            self.dispatch()
        except Failure as error:
            self.reply({'code': error.code, 'message': error.message}, error.status)
        except (KeyError, TypeError, ValueError, OSError):
            self.reply({'code': 'invalid_input', 'message': '资料或连接无法验证，请保留原稿后重试。'}, 422)
        except Exception:
            self.reply({'code': 'internal_error', 'message': '服务未能完成操作，原任务记录仍保留。'}, 500)

    do_GET = handle_request
    do_POST = handle_request
    do_PUT = handle_request


def main():
    parser = argparse.ArgumentParser(description=__doc__)
    parser.add_argument('--state', type=Path, default=Path(__file__).parent/'.state')
    parser.add_argument('--env-file', type=Path, default=Path(__file__).parent/'.env.local')
    parser.add_argument('--hostname', default='localhost')
    parser.add_argument('--port', type=int, default=7443)
    parser.add_argument('--listen', default='127.0.0.1')
    parser.add_argument('--init', action='store_true')
    parser.add_argument('--local-gateway',action='store_true',help='Explicit local proxy credential handshake; never invokes a model during startup.')
    parser.add_argument('--clear-generation-hold', action='store_true',
                        help='Operator confirmation that account limits were addressed; never resumes old jobs or sends requests.')
    args = parser.parse_args(); root = args.state.resolve()
    if args.init:
        initialize(root, args.hostname, args.port)
        print('Private connection file saved at '+str(root/'connection.homescene-generator'))
        print('Provider credentials were not created or changed.'); return
    if args.clear_generation_hold:
        if not (root/'tasks.sqlite3').is_file():
            raise SystemExit('No existing coordinator state was found; nothing was changed')
        engine = Engine(root, OpenAIProvider(load_environment(args.env_file)))
        print(json.dumps(engine.clear_generation_hold(confirmed=True))); return
    connection = json.loads((root/'connection.homescene-generator').read_bytes())
    if urllib.parse.urlsplit(connection['url']).port != args.port:
        raise ValueError('Configured port differs from the connection file')
    lock_file = open(root/'.process-lock', 'a')
    try:
        fcntl.flock(lock_file.fileno(), fcntl.LOCK_EX | fcntl.LOCK_NB)
    except OSError:
        raise SystemExit('This coordinator state directory is already in use') from None
    environment=load_environment(args.env_file)
    provider=OpenAIProvider.from_local_gateway(environment) if args.local_gateway else OpenAIProvider(environment)
    engine = Engine(root, provider)
    engine.recover()
    if engine.model_worker is not None:engine.model_worker.recover()
    server = CoordinatorHTTPServer((args.listen, args.port), engine, connection['token'])
    context = ssl.SSLContext(ssl.PROTOCOL_TLS_SERVER); context.minimum_version = ssl.TLSVersion.TLSv1_2
    context.load_cert_chain(root/'server.crt', root/'server.key')
    server.socket = context.wrap_socket(server.socket, server_side=True)
    def worker():
        while True:
            if not engine.run_next() and not (engine.model_worker is not None and engine.model_worker.run_next()):
                time.sleep(.25)
    threading.Thread(target=worker, daemon=True).start()
    print('HomeScene development coordinator listening on '+connection['url'], flush=True)
    server.serve_forever()


if __name__ == '__main__':
    main()
