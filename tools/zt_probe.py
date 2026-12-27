#!/usr/bin/env python3
"""
zt_probe.py — สคริปต์ช่วยสแกนพอร์ต TFT / DVR ของรถ Zontes ผ่าน Windows PC
วิธีใช้:
  1. เชื่อม Windows PC เข้า Wi-Fi ของหน้าปัดรถ Zontes (หรือ Wi-Fi กล้อง DVR)
  2. รัน: python zt_probe.py --host 192.168.43.1
     (หรือเปลี่ยน IP เป็น Gateway ของวง Wi-Fi รถที่ได้จากคำสั่ง ipconfig)
"""
import argparse
import socket
import urllib.request
from concurrent.futures import ThreadPoolExecutor

COMMON_PORTS = [
    80, 443, 554, 1935, 2222, 3000, 4000, 5000, 5001, 6000,
    7000, 7070, 8000, 8001, 8080, 8081, 8088, 8443, 8888, 9000,
    9001, 9090, 9999, 10000, 12345, 50000, 55555,
]


def check_tcp(host: str, port: int, timeout: float = 0.8) -> tuple[int, bool]:
    with socket.socket(socket.AF_INET, socket.SOCK_STREAM) as s:
        s.settimeout(timeout)
        try:
            return port, s.connect_ex((host, port)) == 0
        except OSError:
            return port, False


def probe_http(host: str, port: int) -> str:
    url = f"http://{host}:{port}/"
    try:
        req = urllib.request.Request(url, method="GET")
        with urllib.request.urlopen(req, timeout=1.5) as resp:
            return f"HTTP {resp.status} ({resp.headers.get('Server', 'unknown')})"
    except Exception as exc:
        return str(exc)[:60]


def main() -> None:
    parser = argparse.ArgumentParser(description="Probe Zontes TFT / DVR TCP ports")
    parser.add_argument("--host", required=True, help="IP ของหน้าปัดรถ / Gateway (ดูได้จาก ipconfig)")
    parser.add_argument("--all", action="store_true", help="สแกนพอร์ต 1-10000 (ช้ากว่าแต่ครบ)")
    args = parser.parse_args()

    ports = list(range(1, 10001)) if args.all else COMMON_PORTS
    print(f"[*] กำลังสแกน {args.host} จำนวน {len(ports)} พอร์ต...")

    open_ports = []
    with ThreadPoolExecutor(max_workers=64) as pool:
        for port, is_open in pool.map(lambda p: check_tcp(args.host, p), ports):
            if is_open:
                open_ports.append(port)

    if not open_ports:
        print("[!] ไม่พบพอร์ต TCP ที่เปิด ลองเช็ก IP Gateway ด้วยคำสั่ง ipconfig หรือใช้ --all")
        return

    print(f"[+] พบพอร์ตเปิดทั้งหมด {len(open_ports)} พอร์ต:")
    for port in sorted(open_ports):
        extra = probe_http(args.host, port) if port in (80, 8000, 8080, 8081, 8088, 9000) else ""
        suffix = f" -> {extra}" if extra else ""
        print(f"    - TCP {port}{suffix}")


if __name__ == "__main__":
    main()
