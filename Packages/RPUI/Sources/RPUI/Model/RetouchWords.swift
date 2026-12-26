import RPEngine

/// What "Tẩy vết" tells the user. A phone has no ⌥, ⌘ or brackets: buttons of the
/// panel stand in for them (docs/ADR-0054).
enum RetouchWords {
    #if os(iOS)
        static let isTouch = true
    #else
        static let isTouch = false
    #endif

    /// `tap` is what the next press is for, when a button of the panel said so.
    static func hint(
        mode: RetouchMode, hasSource: Bool, tap: RetouchPress.Key, touch: Bool = isTouch
    ) -> String {
        switch (tap, mode) {
        case (.option, .remove), (.option, .hair): return "Bấm vào vết muốn bỏ"
        case (.option, _): return "Bấm vào chỗ muốn lấy mẫu"
        case (.command, _): return "Bấm vào vết muốn sửa"
        case (.none, _): break
        }
        if touch {
            switch mode {
            case .remove: return "Chạm hoặc tô lên vết · hai ngón để phóng và kéo ảnh"
            case .hair: return "Tô dọc theo tóc, trùm lên các sợi bay · hai ngón để phóng và kéo ảnh"
            case .heal:
                return hasSource
                    ? "Tô lên vết, mẫu lấy từ chỗ có dấu cộng" : "Tô luôn, hoặc bấm Chọn nguồn trước"
            case .clone:
                return hasSource
                    ? "Tô lên vết, mẫu lấy từ chỗ có dấu cộng" : "Bấm Chọn nguồn trước rồi mới tô"
            }
        }
        if mode == .remove {
            return "Xoá · bấm hoặc tô trùm lên vết · giữ ⌥ để thấy các vết, bấm vào để bỏ · [ ] đổi cỡ"
        }
        if mode == .hair {
            return "Tóc con · tô dọc theo tóc, trùm lên các sợi bay · giữ ⌥ để thấy các vết, bấm vào để bỏ · [ ] đổi cỡ"
        }
        if hasSource {
            return "\(mode.title) · tô lên vết, mẫu lấy từ chỗ có dấu cộng · giữ ⌥ và bấm để đổi mẫu"
        }
        return mode == .clone
            ? "Sao chép · giữ ⌥ và bấm vào chỗ muốn chép, rồi tô"
            : "Vá · giữ ⌥ và bấm vào chỗ lấy mẫu rồi tô, hoặc tô luôn để máy tự tìm mẫu"
    }

    static func help(_ mode: RetouchMode, touch: Bool = isTouch) -> String {
        let pick = touch ? "Bấm Chọn nguồn rồi chạm" : "Giữ ⌥ và bấm"
        switch mode {
        case .remove:
            return "\(touch ? "Chạm" : "Bấm") hoặc tô trùm lên vết, máy tự tìm chỗ lành gần đó để che rồi hoà màu cho khớp. Cục lồi ở mép da cũng làm vậy."
        case .heal:
            return "\(pick) vào chỗ da đẹp, rồi tô lên vết. Vân lấy từ mẫu, còn màu và sáng thì theo chỗ được vá."
        case .clone:
            return "\(pick) vào chỗ muốn chép, rồi tô sang chỗ cần che. Chép y nguyên, không hoà màu, nên hợp với viền áo, sợi tóc và các đường thẳng."
        case .hair:
            return "Tô dọc theo mép tóc, trùm lên những sợi bay ra ngoài. Máy tìm từng sợi rồi lấp bằng nền ở ngay sau nó, nên không cần chọn mẫu."
        }
    }

    /// What "Tóc con" takes.
    static func reach(all: Bool) -> String {
        all
            ? "Lấy hết tóc dưới cọ, dùng cho chùm tóc rối. Chỉ tô vào phần muốn bỏ, đừng tô vào mái tóc."
            : "Chỉ lấy những sợi tách riêng, còn mái tóc dày thì giữ nguyên. Nền càng trơn thì càng sạch."
    }

    static func keys(_ mode: RetouchMode, touch: Bool = isTouch) -> String {
        var lines =
            touch
            ? [
                "Một ngón để tô, hai ngón để phóng to và kéo ảnh.",
                "Muốn sửa một vết cũ thì bấm Chọn vết cho viền hiện lên rồi chạm vào nó, sau đó kéo vòng lấy mẫu, đổi kiểu hoặc đổi cỡ.",
            ]
            : [
                "Phím [ và ] đổi cỡ cọ. Cuộn để di chuyển ảnh, giữ ⌥ và cuộn để phóng to.",
                "Phím ⌫ bỏ vết vừa tô. Muốn sửa một vết cũ thì giữ ⌘ cho viền hiện lên và bấm vào nó, rồi kéo vòng lấy mẫu, đổi kiểu hoặc đổi cỡ.",
            ]
        if mode == .hair {
            // It has nothing to drag.
            lines = lines.map { $0.replacingOccurrences(of: "kéo vòng lấy mẫu, ", with: "") }
        }
        switch mode {
        case .remove, .hair:
            lines.append(
                touch
                    ? "Bấm Bỏ một vết thì các vết đã xoá hiện viền, chạm vào vết nào để bỏ vết đó. Chạm thường thì luôn thêm vết mới."
                    : "Giữ ⌥ thì các vết đã xoá hiện viền, bấm vào vết nào để bỏ vết đó. Bấm thường thì luôn thêm vết mới.")
        case .heal:
            lines.append("Mỗi lần tô đều lấy từ đúng chỗ đã \(touch ? "chọn làm nguồn" : "bấm ⌥").")
        case .clone:
            lines.append(
                "Tô nhiều lần thì mẫu chạy theo cọ, cho tới khi \(touch ? "chọn nguồn" : "bấm ⌥") chỗ khác.")
        }
        return lines.joined(separator: "\n")
    }

    static func needsSource(touch: Bool = isTouch) -> String {
        touch
            ? "Bấm Chọn nguồn rồi chạm vào chỗ muốn chép trước, sau đó tô vào đây."
            : "Giữ ⌥ và bấm vào chỗ muốn chép trước, rồi tô vào đây."
    }
    static let nothingThere = "Không có vết nào ở đó. Bấm lại đúng vào vết."
}
