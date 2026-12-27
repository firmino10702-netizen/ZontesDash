import Foundation

/// ดึงรายการไฟล์วิดีโอจากกล้อง DVR ของรถผ่าน HTTP API บน Wi-Fi
@MainActor
final class DVRClient: ObservableObject {
    @Published var clips: [DVRClip] = []
    @Published var statusText: String = "พร้อมตรวจสอบกล้อง DVR"
    @Published var isLoading: Bool = false

    /// ตรวจสอบการเชื่อมต่อกับ DVR และลองดึงรายการไฟล์
    func fetchClipList(baseURLString: String) async {
        guard let baseURL = URL(string: baseURLString.trimmingCharacters(in: .whitespacesAndNewlines)) else {
            statusText = "URL ของ DVR ไม่ถูกต้อง"
            return
        }

        isLoading = true
        statusText = "กำลังดึงรายการไฟล์..."
        defer { isLoading = false }

        // Endpoint ตัวอย่างยอดนิยมของกล้องติดรถตระกูล Novatek/HiSilicon (ปรับตามผลสแกนจาก zt_probe.py)
        let candidatePaths = [
            "/?custom=1&cmd=3015",
            "/cgi-bin/hisnet/getdirfilelist.cgi",
            "/files"
        ]

        var config = URLSessionConfiguration.default
        config.timeoutIntervalForRequest = 4.0
        let session = URLSession(configuration: config)

        for path in candidatePaths {
            guard let url = URL(string: baseURL.absoluteString + path) else { continue }
            do {
                let (data, response) = try await session.data(from: url)
                if let http = response as? HTTPURLResponse, (200...299).contains(http.statusCode) {
                    let body = String(decoding: data, as: UTF8.self)
                    let parsed = Self.extractVideoPaths(from: body, baseURL: baseURL)
                    clips = parsed
                    statusText = parsed.isEmpty ? "เชื่อมต่อได้แล้ว แต่ยังไม่พบรายการไฟล์ (.MP4/.TS)" : "พบ \(parsed.count) คลิป"
                    return
                }
            } catch {
                continue
            }
        }

        statusText = "ติดต่อ DVR ไม่ได้ (ตรวจว่าต่อ Wi-Fi กล้อง/รถอยู่)"
    }

    private static func extractVideoPaths(from text: String, baseURL: URL) -> [DVRClip] {
        let pattern = #"(/[A-Za-z0-9_\-/]+\.(?:MP4|mp4|TS|ts))"#
        guard let regex = try? NSRegularExpression(pattern: pattern) else { return [] }
        let range = NSRange(text.startIndex..., in: text)
        let matches = regex.matches(in: text, range: range)

        var seen = Set<String>()
        var result: [DVRClip] = []
        for match in matches {
            guard let r = Range(match.range(at: 1), in: text) else { continue }
            let path = String(text[r])
            guard seen.insert(path).inserted,
                  let url = URL(string: baseURL.absoluteString + path) else { continue }
            let name = URL(fileURLWithPath: path).lastPathComponent
            result.append(DVRClip(name: name, path: path, url: url, sizeText: "พร้อมเล่น/ดาวน์โหลด"))
        }
        return result
    }
}
