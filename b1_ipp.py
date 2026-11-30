"""Loopback IPP print service for one-page NIIMBOT B1 USB jobs."""
import argparse
from collections import OrderedDict
from http.server import BaseHTTPRequestHandler, HTTPServer
import io
from pathlib import Path
import re
import struct
import subprocess
import tempfile
import uuid

from pwg_to_b1 import bmp, read_exact, read_page, MAX_INPUT

PATH = "/ipp/print"
MEDIA = "custom_b1-label_50x30mm"
FORMAT = "image/pwg-raster"
OPERATIONS = (2, 4, 5, 6, 8, 9, 10, 11)
LIMIT = MAX_INPUT + 65536


def integer(value):
    return struct.pack(">i", value)


def field(tag, name, value):
    name = name.encode()
    if isinstance(value, str):
        value = value.encode()
    return bytes([tag]) + struct.pack(">H", len(name)) + name + struct.pack(">H", len(value)) + value


def values(tag, name, *items):
    return b"".join(field(tag, name if index == 0 else "", value) for index, value in enumerate(items))


def number(name, value, tag=0x21):
    return field(tag, name, integer(value))


def member(name, value, tag=0x21):
    return field(0x4A, "", name) + field(tag, "", value)


def media_collection(name):
    result = field(0x34, name, b"")
    result += member("media-size", b"", 0x34)
    result += member("x-dimension", integer(5000)) + member("y-dimension", integer(3000))
    result += field(0x37, "", b"")
    for direction, margin in (("left", 100), ("right", 100), ("top", 0), ("bottom", 0)):
        result += member("media-" + direction + "-margin", integer(margin))
    return result + field(0x37, "", b"")


def parse(body):
    source = io.BytesIO(body)
    version, op, request_id = struct.unpack(">2sHI", read_exact(source, 8))
    attrs = {}
    name = ""
    depth = 0
    while True:
        tag = read_exact(source, 1)[0]
        if tag == 3:
            if depth:
                raise ValueError("Unclosed IPP collection.")
            break
        if tag < 0x10:
            name = ""
            continue
        name_size = struct.unpack(">H", read_exact(source, 2))[0]
        if name_size:
            name = read_exact(source, name_size).decode("ascii")
        size = struct.unpack(">H", read_exact(source, 2))[0]
        value = read_exact(source, size)
        if not depth and name:
            attrs.setdefault(name, []).append(value)
        if tag == 0x34:
            depth += 1
        elif tag == 0x37:
            depth -= 1
            if depth < 0:
                raise ValueError("Unexpected IPP collection end.")
    return version, op, request_id, attrs, source.read()


class Printer:
    def __init__(self, uri, port, preview_dir=None, connection_file=None):
        self.uri = uri
        self.port = port
        self.preview_dir = preview_dir
        self.connection_file = connection_file
        self.jobs = OrderedDict()
        self.next_id = 1

    def attributes(self):
        attrs = {}
        for tag, name, items in (
            (0x45, "printer-uri-supported", [self.uri]),
            (0x42, "printer-name", ["NIIMBOT B1"]),
            (0x41, "printer-info", ["NIIMBOT B1 USB"]),
            (0x41, "printer-make-and-model", ["NIIMBOT B1"]),
            (0x45, "printer-uuid", [f"urn:uuid:{uuid.uuid5(uuid.NAMESPACE_URL, self.uri)}"]),
            (0x44, "ipp-versions-supported", ["1.1", "2.0"]),
            (0x44, "uri-authentication-supported", ["none"]),
            (0x44, "uri-security-supported", ["none"]),
            (0x47, "charset-configured", ["utf-8"]),
            (0x47, "charset-supported", ["utf-8"]),
            (0x48, "natural-language-configured", ["en"]),
            (0x48, "generated-natural-language-supported", ["en"]),
            (0x49, "document-format-default", [FORMAT]),
            (0x49, "document-format-supported", [FORMAT]),
            (0x44, "compression-supported", ["none"]),
            (0x44, "pwg-raster-document-type-supported", ["sgray_1", "sgray_8"]),
            (0x44, "pwg-raster-document-sheet-back", ["normal"]),
            (0x44, "print-color-mode-default", ["monochrome"]),
            (0x44, "print-color-mode-supported", ["monochrome"]),
            (0x44, "sides-default", ["one-sided"]),
            (0x44, "sides-supported", ["one-sided"]),
            (0x44, "media-default", [MEDIA]),
            (0x44, "media-ready", [MEDIA]),
            (0x44, "media-supported", [MEDIA]),
            (0x44, "printer-state-reasons", ["none"]),
            (0x44, "job-creation-attributes-supported", ["copies", "media", "media-col", "print-color-mode", "sides"]),
            (0x23, "operations-supported", [integer(op) for op in OPERATIONS]),
            (0x23, "printer-state", [integer(3)]),
            (0x22, "printer-is-accepting-jobs", [b"\x01"]),
            (0x22, "color-supported", [b"\x00"]),
            (0x22, "multiple-document-jobs-supported", [b"\x00"]),
            (0x21, "queued-job-count", [integer(sum(state == 3 for state in self.jobs.values()))]),
            (0x21, "copies-default", [integer(1)]),
            (0x33, "copies-supported", [integer(1) * 2]),
        ):
            attrs[name] = values(tag, name, *items)
        for name in ("printer-resolution-default", "printer-resolution-supported", "pwg-raster-document-resolution-supported"):
            attrs[name] = field(0x32, name, integer(203) * 2 + b"\x03")
        for name in ("media-col-default", "media-col-ready", "media-col-database"):
            attrs[name] = media_collection(name)
        return attrs

    def create_job(self):
        if len(self.jobs) >= 64:
            self.jobs.popitem(last=False)
        job = self.next_id
        self.next_id += 1
        self.jobs[job] = 3
        return job

    def job_attributes(self, job):
        return (
            b"\x02" + number("job-id", job)
            + field(0x45, "job-uri", f"{self.uri}/{job}")
            + field(0x45, "job-printer-uri", self.uri)
            + number("job-state", self.jobs[job], 0x23)
            + field(0x44, "job-state-reasons", {3: "job-incoming", 7: "job-canceled-by-user", 8: "aborted-by-system", 9: "job-completed-successfully"}[self.jobs[job]])
        )

    def render(self, document, job):
        image = bmp(read_page(document))
        if self.preview_dir is not None:
            (self.preview_dir / f"job-{job}.bmp").write_bytes(image)
            return
        with tempfile.TemporaryDirectory(prefix="b1-ipp-") as directory:
            target = Path(directory) / "label.bmp"
            target.write_bytes(image)
            backend = Path(__file__).with_name("Print-B1.ps1").resolve()
            selected = "usb"
            if self.connection_file is not None:
                try:
                    selected = self.connection_file.read_text(encoding="ascii").strip()
                except FileNotFoundError:
                    pass
            if re.fullmatch(r"[0-9]{1,15}/[01]", selected):
                connection = ["-BluetoothId", selected]
            elif selected == "usb":
                connection = ["-AutoPort"] if self.port == "auto" else ["-PortName", self.port]
            else:
                raise RuntimeError("Choose USB or scan for a B1 in setup.")
            result = subprocess.run(
                ["powershell.exe", "-NoProfile", "-NonInteractive", "-ExecutionPolicy", "Bypass",
                 "-File", str(backend), "-ImagePath", str(target), "-ExactRaster", *connection],
                capture_output=True, text=True, timeout=90, creationflags=getattr(subprocess, "CREATE_NO_WINDOW", 0),
            )
            if result.returncode:
                raise RuntimeError(result.stderr.strip() or "USB print failed.")

    def process(self, op, attrs, document):
        def first(name, default=b""):
            return attrs.get(name, [default])[0]

        if op == 11:
            requested = attrs.get("requested-attributes", [])
            all_attrs = self.attributes()
            return 0, b"\x04" + b"".join(
                data for key, data in all_attrs.items()
                if not requested or b"all" in requested or key.encode() in requested
            )
        if op == 10:
            return 0, b"".join(self.job_attributes(job) for job in self.jobs)
        if op not in OPERATIONS:
            return 0x0501, b""
        if op in (2, 4, 5, 6):
            if first("document-format", FORMAT.encode()) != FORMAT.encode():
                return 0x040A, b""
            if first("compression", b"none") != b"none" or first("copies", integer(1)) != integer(1):
                return 0x040B, b""
        if op == 4:
            return 0, b""
        if op in (2, 5):
            job = self.create_job()
            if op == 5:
                return 0, self.job_attributes(job)
        else:
            identifier = first("job-id")
            job = int.from_bytes(identifier, "big") if len(identifier) == 4 else 0
            if not job and first("job-uri"):
                try:
                    job = int(first("job-uri").rsplit(b"/", 1)[-1])
                except ValueError:
                    pass
            if job not in self.jobs:
                return 0x0406, b""
            if op == 9:
                return 0, self.job_attributes(job)
            if self.jobs[job] != 3:
                return 0x0404, b""
            if op == 8:
                self.jobs[job] = 7
                return 0, b""
            if first("last-document") != b"\x01":
                return 0x040B, b""

        try:
            if len(document) > MAX_INPUT:
                raise ValueError("PWG document exceeds the single-label limit.")
            self.render(document, job)
        except (ValueError, OSError, RuntimeError, subprocess.TimeoutExpired) as error:
            print(f"Job {job}: {error}", flush=True)
            self.jobs[job] = 8
            return (0x0411 if isinstance(error, ValueError) else 0x0500), self.job_attributes(job)
        self.jobs[job] = 9
        return 0, self.job_attributes(job)


class Handler(BaseHTTPRequestHandler):
    def do_GET(self):
        if self.path != "/health" or not self.server.managed:
            self.send_error(404)
            return
        payload = b"NIIMBOT B1 managed IPP\n"
        self.send_response(200)
        self.send_header("Content-Type", "text/plain")
        self.send_header("Content-Length", str(len(payload)))
        self.end_headers()
        self.wfile.write(payload)

    def setup(self):
        self.request.settimeout(15)
        super().setup()

    def body(self):
        if self.headers.get("Transfer-Encoding", "").lower() == "chunked":
            body = bytearray()
            while True:
                count = int(self.rfile.readline(128).split(b";", 1)[0].strip(), 16)
                if count < 0 or count > LIMIT - len(body):
                    raise ValueError("IPP request too large.")
                if count == 0:
                    while True:
                        trailer = self.rfile.readline(8192)
                        if trailer in (b"", b"\r\n"):
                            return body
                body.extend(read_exact(self.rfile, count))
                if read_exact(self.rfile, 2) != b"\r\n":
                    raise ValueError("Invalid HTTP chunk.")
        count = int(self.headers["Content-Length"])
        if not 0 <= count <= LIMIT:
            raise ValueError("IPP request too large.")
        return read_exact(self.rfile, count)

    def do_POST(self):
        if self.path != PATH:
            self.send_error(404)
            return
        if self.headers.get_content_type() != "application/ipp":
            self.send_error(415)
            return
        try:
            if self.headers.get("Expect", "").lower() == "100-continue":
                self.wfile.write(b"HTTP/1.1 100 Continue\r\n\r\n")
            version, op, request_id, attrs, document = parse(self.body())
        except (ValueError, TypeError, OSError):
            self.send_error(400)
            return
        status, response = self.server.printer.process(op, attrs, document)
        header = struct.pack(">2sHI", version, status, request_id)
        payload = header + b"\x01" + field(0x47, "attributes-charset", "utf-8")
        payload += field(0x48, "attributes-natural-language", "en") + response + b"\x03"
        self.send_response(200)
        self.send_header("Content-Type", "application/ipp")
        self.send_header("Content-Length", str(len(payload)))
        self.end_headers()
        self.wfile.write(payload)


def main():
    parser = argparse.ArgumentParser(description=__doc__)
    parser.add_argument("--usb-port", default="COM8")
    parser.add_argument("--listen-port", type=int, default=8631)
    parser.add_argument("--preview-dir", type=Path, help="Write images without sending them to USB")
    parser.add_argument("--stop-file", type=Path)
    parser.add_argument("--connection-file", type=Path)
    args = parser.parse_args()
    if args.preview_dir is not None:
        args.preview_dir.mkdir(parents=True, exist_ok=True)
    with HTTPServer(("127.0.0.1", args.listen_port), Handler) as server:
        server.managed = args.stop_file is not None
        uri = f"ipp://127.0.0.1:{server.server_port}{PATH}"
        server.printer = Printer(uri, args.usb_port, args.preview_dir, args.connection_file)
        print(f"NIIMBOT B1 listening at {uri}", flush=True)
        try:
            if args.stop_file is None:
                server.serve_forever()
            else:
                server.timeout = 0.5
                while not args.stop_file.exists():
                    server.handle_request()
        except KeyboardInterrupt:
            pass


if __name__ == "__main__":
    main()
