#if ACCEPTANCE && os(iOS)
import Foundation

/// 验收用来在指定位置真正杀掉进程。整个函数和每个调用点都包在 `#if ACCEPTANCE && os(iOS)` 里，
/// 别的构建里连断点名字都没有。
func crashPoint(_ name: String) {
    let environment = ProcessInfo.processInfo.environment
    guard environment["FUBIAO_CRASH_AT"] == name else { return }
    // 留个记号，脚本据此分清是在这里杀的，还是别处闪退。
    if let marker = environment["FUBIAO_CRASH_MARKER"] { FileManager.default.createFile(atPath: marker, contents: Data()) }
    kill(getpid(), SIGKILL)
}
#endif
