# ADR-0030: Preset là một lớp màu riêng nằm trên phần chỉnh của ảnh

2026-12-23. Code: `RPCore/Look.swift`, `ColorRenderNode.Layer`, `RPUI/Views/LookLayerRow.swift`.

## Vấn đề

Preset ghi thẳng vào nhóm Màu và đưa mọi thanh nó không có về 0. Cân bằng trắng và phơi sáng từng ảnh trước, rồi áp một
preset cho cả bộ, là mất sạch phần vừa cân.

## Quyết định

- `EditState.sections["color"]` là phần chỉnh của riêng ảnh. `sections["look"]` là màu của preset, kèm `amount`
  (0…100), `presetName`, `presetID`. Render: Màu (stage 100), rồi Look (stage 110), cùng một kernel.
- Cường độ nhân vào giá trị các thanh, như Amount của Lightroom. `amount` được ghi cả khi bằng 0.
- File preset không đổi: màu vẫn nằm dưới khoá `color`.
- Phơi sáng và nhiệt độ mà **preset** mang theo vẫn có tác dụng, cộng thêm lên trên chỉ số của ảnh. Vài preset dựng sẵn
  dùng nhiệt độ làm màu ("Điện ảnh" −8).
- "Gốc" bỏ lớp preset và phần màu chỉnh tay, giữ cân bằng trắng và phơi sáng.
- Lưu preset từ ảnh: gộp lớp preset với phần màu chỉnh tay, bỏ cân bằng trắng và phơi sáng của ảnh.
- Dán thiết lập có thêm lựa chọn giữ cân bằng trắng và phơi sáng của từng ảnh. Dán thường vẫn dán tất cả.

## Hệ quả

- Áp preset xong thì các thanh trong panel Màu không nhảy theo giá trị preset nữa (đảo lại hành vi 2026-09-23). Panel có
  dòng "Preset: tên, cường độ, Bỏ preset" để biết màu đến từ đâu.
- Ảnh đã áp preset bằng bản cũ có giá trị nằm trong nhóm Màu, không phân biệt được với chỉnh tay nên không chuyển đổi.
  Áp preset mới lên ảnh đó thì hai lớp chồng nhau; bấm "Gốc" trước.
- Lưu preset khi cả hai lớp cùng chỉnh một thanh thì cộng hai số, gần đúng chứ không trùng khít.
