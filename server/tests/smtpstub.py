"""本地假 SMTP 服务：只在 127.0.0.1，自签证书，收到的邮件留在内存里。"""
import datetime
import ipaddress
import socketserver
import ssl
import threading
import time
from email import policy
from email.message import EmailMessage
from email.parser import BytesParser

from cryptography import x509
from cryptography.hazmat.primitives import hashes, serialization
from cryptography.hazmat.primitives.asymmetric import ec
from cryptography.x509.oid import NameOID


def make_cert(directory):
    key = ec.generate_private_key(ec.SECP256R1())
    name = x509.Name([x509.NameAttribute(NameOID.COMMON_NAME, "127.0.0.1")])
    now = datetime.datetime.now(datetime.UTC)
    cert = (x509.CertificateBuilder().subject_name(name).issuer_name(name).public_key(key.public_key())
            .serial_number(x509.random_serial_number()).not_valid_before(now - datetime.timedelta(days=1))
            .not_valid_after(now + datetime.timedelta(days=2))
            .add_extension(x509.SubjectAlternativeName([x509.IPAddress(ipaddress.ip_address("127.0.0.1"))]), False)
            .add_extension(x509.BasicConstraints(ca=True, path_length=None), True)
            .add_extension(x509.KeyUsage(True, False, False, False, False, True, False, False, False), True)
            .add_extension(x509.SubjectKeyIdentifier.from_public_key(key.public_key()), False)
            .sign(key, hashes.SHA256()))
    pem, keyfile = directory / "smtp.pem", directory / "smtp.key"
    pem.write_bytes(cert.public_bytes(serialization.Encoding.PEM))
    keyfile.write_bytes(key.private_bytes(serialization.Encoding.PEM, serialization.PrivateFormat.PKCS8,
                                          serialization.NoEncryption()))
    return pem, keyfile


class Smtp(socketserver.ThreadingTCPServer):
    daemon_threads = True
    allow_reuse_address = True

    def __init__(self, directory, *, implicit_tls=True, starttls=False):
        self.pem, keyfile = make_cert(directory)
        self.context = ssl.SSLContext(ssl.PROTOCOL_TLS_SERVER)
        self.context.load_cert_chain(self.pem, keyfile)
        self.implicit_tls, self.starttls = implicit_tls, starttls
        self.messages: list[EmailMessage] = []
        self.wire_messages: list[bytes] = []
        self.commands: list[str] = []
        self.delay, self.fail = 0.0, False
        super().__init__(("127.0.0.1", 0), _Session)
        threading.Thread(target=self.serve_forever, daemon=True).start()

    @property
    def port(self) -> int:
        return self.server_address[1]

    def wait(self, n: int, timeout: float = 10) -> list[EmailMessage]:
        end = time.monotonic() + timeout
        while len(self.messages) < n and time.monotonic() < end:
            time.sleep(0.02)
        assert len(self.messages) >= n, f"只收到 {len(self.messages)} 封邮件"
        return self.messages

    def handle_error(self, request, client_address):
        pass


class _Session(socketserver.BaseRequestHandler):
    def handle(self):
        srv: Smtp = self.server
        sock = self.request
        sock.settimeout(10)
        if srv.implicit_tls:
            sock = srv.context.wrap_socket(sock, server_side=True)
        f = sock.makefile("rb")

        def say(line: str):
            sock.sendall((line + "\r\n").encode())
        time.sleep(srv.delay)
        say("220 stub")
        while line := f.readline():
            verb = line.split()[0].decode().upper() if line.split() else ""
            srv.commands.append(verb)
            if verb == "EHLO":
                say("250-stub\r\n250 STARTTLS" if srv.starttls else "250 stub")
            elif verb == "STARTTLS" and srv.starttls:
                say("220 go")
                sock = srv.context.wrap_socket(sock, server_side=True)
                f = sock.makefile("rb")
            elif verb == "DATA":
                say("354 go")
                body = bytearray()
                while (part := f.readline()) != b".\r\n":
                    if not part:
                        return
                    body.extend(part[1:] if part.startswith(b"..") else part)
                if srv.fail:
                    say("554 no")
                else:
                    raw = bytes(body)
                    msg = BytesParser(policy=policy.default).parsebytes(raw)
                    srv.wire_messages.append(raw)
                    srv.messages.append(msg)
                    say("250 ok")
            elif verb == "QUIT":
                say("221 bye")
                return
            else:
                say("250 ok")
