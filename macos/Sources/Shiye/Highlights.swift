import Foundation

extension Reading {
    /// 列表和标题下只写最突出的判断：先写负面，再写真正突出的优点。
    /// 「标题相符」「无推广」这类只是没有问题，不算亮点。
    func highlights(_ limit: Int) -> [Assessment] {
        let marks = assessments ?? []
        return Array((marks.filter { $0.tone < 0 } + marks.filter { $0.tone > 0 && $0.level == "high" }).prefix(limit))
    }
}
