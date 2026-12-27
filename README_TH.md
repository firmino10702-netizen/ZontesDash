# ZontesDash (iOS v1 Starter) — คู่มือสำหรับผู้ใช้ Windows

โปรเจกต์ **SwiftUI + ReplayKit Broadcast Extension** สำหรับสร้างแอป Companion ใช้เองกับรถ **Zontes 368G** โดยไม่ต้องมีเครื่อง Mac ในการ Build

## โครงสร้างในโฟลเดอร์
- `ZontesDash/` — ตัวแอปหลัก (สแกน QR, ต่อ Wi-Fi หน้าปัด, VideoToolbox H.264, MapKit HUD, BLE PKE/TPMS, DVR, บันทึกน้ำมัน/เช็กระยะ)
- `BroadcastExtension/` — ReplayKit Broadcast Upload Extension สำหรับ Mirror หน้าจอ iPhone ขึ้นจอ TFT
- `.github/workflows/build-ios-unsigned.yml` — สคริปต์ **GitHub Actions (macOS)** สำหรับ Build ไฟล์ `.ipa` บนคลาวด์โดยไม่ต้องมีเครื่อง Mac
- `tools/zt_probe.py` — สคริปต์ Python รันบน Windows เพื่อสแกน IP/Port ของจอ TFT และกล้อง DVR
- `project.yml` — ไฟล์โครงสร้างโปรเจกต์สำหรับ `xcodegen`

---

## ขั้นตอนที่ 1: Build ไฟล์ `.ipa` จาก Windows (ผ่าน GitHub Actions ฟรี)
1. สร้าง Repository ใหม่บน GitHub (ตั้งเป็น Private ได้)
2. อัปโหลดไฟล์ทั้งหมดในโฟลเดอร์นี้ขึ้น branch `main` (รวมโฟลเดอร์ `.github/`)
3. ไปที่แท็บ **Actions** บน GitHub → เลือก **Build Unsigned iOS IPA** → รอประมาณ 3–5 นาที
4. เมื่อ Build เสร็จ ดาวน์โหลดไฟล์ `ZontesDash-unsigned.ipa` จากหัวข้อ **Artifacts**

## ขั้นตอนที่ 2: ติดตั้งลง iPhone จาก Windows
- ใช้โปรแกรม **Sideloadly** หรือ **Impactor** บน Windows
- เสียบสาย iPhone เข้าคอม → เลือกไฟล์ `ZontesDash-unsigned.ipa` → ลงชื่อด้วย Apple ID ของคุณ
- บน iPhone ไปที่ **Settings › Privacy & Security › Developer Mode** (เปิดแล้วรีสตาร์ท) และ **General › VPN & Device Management** กด Trust Apple ID ของคุณ
- *(Apple ID ฟรีอยู่ได้ 7 วัน / หากใช้ SideStore จะรีเฟรชอัตโนมัติบน iPhone โดยไม่ต้องต่อคอม)*

## ขั้นตอนที่ 3: สแกนหาพอร์ตจริงของ Zontes 368G (บน Windows)
1. เปิดสวิตช์รถ Zontes 368G แล้วให้ Windows ต่อ Wi-Fi ของหน้าปัดรถ (หรือ DVR)
2. เปิด PowerShell / CMD พิมพ์ `ipconfig` ดูค่า **Default Gateway**
3. รันคำสั่ง:
   ```bash
   python tools/zt_probe.py --host <IP_Gateway>
   ```
4. นำค่า IP และ Port ที่สแกนเจอไปกรอกในหน้า **ตั้งค่า** ของแอป (และส่งผลกลับมาให้ผมปรับ Packet Header / BLE Frame ของรุ่นรถคุณให้ตรงรุ่นได้เลย)
