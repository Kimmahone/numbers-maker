// AppleScript 실행과 iWork 앱(Numbers·Keynote·Pages) 열기. 만들기와 파일 바꾸기가 함께 씁니다.
import Foundation
import AppKit

func appleScriptString(_ s: String) -> String {
    "\"" + s.replacingOccurrences(of: "\\", with: "\\\\").replacingOccurrences(of: "\"", with: "\\\"") + "\""
}

/// iWork 앱 번들 ID: 새 판은 com.apple.X, 예전 판은 com.apple.iWork.X
func iWorkID(_ app: String, legacy: Bool) -> String { legacy ? "com.apple.iWork.\(app)" : "com.apple.\(app)" }
func appInstalled(_ id: String) -> Bool { NSWorkspace.shared.urlForApplication(withBundleIdentifier: id) != nil }
/// 새 판이 있으면 새 판, 없으면 예전 판. 예전 판은 새 판과 함께 있으면 "새로운 버전 사용" 창 때문에 멈출 수 있습니다.
func installedIWork(_ app: String) -> String? {
    let new = iWorkID(app, legacy: false), old = iWorkID(app, legacy: true)
    return appInstalled(new) ? new : appInstalled(old) ? old : nil
}

/// osascript로 실행합니다. setCurrent로 실행 중인 프로세스를 넘겨 멈출 수 있게 합니다.
@discardableResult
func runOSAScript(_ source: String, label: String, appName: String,
                  setCurrent: (Process?) -> Void = { _ in }, cancelled: () -> Bool = { false }) throws -> String {
    if cancelled() { throw Fail("멈춤") }
    let dir = FileManager.default.temporaryDirectory.appendingPathComponent("ntb-scripts", isDirectory: true)
    try FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
    let file = dir.appendingPathComponent("\(label)-\(UUID().uuidString).applescript")
    try source.write(to: file, atomically: true, encoding: .utf8)
    defer { try? FileManager.default.removeItem(at: file) }
    let p = Process()
    p.executableURL = URL(fileURLWithPath: "/usr/bin/osascript")
    p.arguments = [file.path]
    let out = Pipe(), err = Pipe()
    p.standardOutput = out
    p.standardError = err
    setCurrent(p)
    defer { setCurrent(nil) }
    try p.run()
    let data = out.fileHandleForReading.readDataToEndOfFile()
    let edata = err.fileHandleForReading.readDataToEndOfFile()
    p.waitUntilExit()
    let text = String(data: data, encoding: .utf8)?.trimmingCharacters(in: .whitespacesAndNewlines) ?? ""
    guard p.terminationStatus == 0 else {
        if cancelled() { throw Fail("멈춤") }
        let e = String(data: edata, encoding: .utf8)?.trimmingCharacters(in: .whitespacesAndNewlines) ?? ""
        if e.contains("-1743") {
            throw Fail("\(appName)를 다룰 권한이 없습니다. 시스템 설정 > 개인정보 보호 및 보안 > 자동화에서 이 앱의 \(appName)를 켠 뒤 다시 해 주세요.")
        }
        if e.contains("-600") { throw Fail("\(appName)가 실행 중이 아닙니다. 잠시 뒤 다시 해 주세요.") }
        if e.contains("-1712") { throw Fail("\(appName)가 제때 대답하지 않았습니다. \(appName)에 열린 안내 창이 있으면 닫고 다시 해 주세요.") }
        throw Fail("\(appName) 자동화가 실패했습니다(\(label)): \(e.isEmpty ? "알 수 없는 오류" : e)")
    }
    return text
}

/// 앱을 뒤에서 열고 AppleScript에 대답할 때까지 기다립니다(안 하면 -600).
func launchIWork(_ appID: String, appName: String, cancelled: () -> Bool = { false }) throws {
    guard appInstalled(appID) else { throw Fail("\(appName)를 찾지 못했습니다. App Store에서 \(appName)를 설치해 주세요.") }
    let open = Process()
    open.executableURL = URL(fileURLWithPath: "/usr/bin/open")
    open.arguments = ["-g", "-b", appID]
    try open.run()
    open.waitUntilExit()
    for _ in 0..<60 {
        if (try? runOSAScript("tell application id \(appleScriptString(appID)) to get version", label: "launch", appName: appName)) != nil { return }
        if cancelled() { throw Fail("멈춤") }
        Thread.sleep(forTimeInterval: 0.5)
    }
    throw Fail("\(appName)가 대답하지 않습니다. \(appName)에 열린 안내 창이 있으면 닫고 다시 해 주세요.")
}
