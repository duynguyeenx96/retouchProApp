# ADR-0031: Cắt, làm thẳng và xoay ảnh

2026-12-23. Code: `RPCore/PhotoCrop.swift`, `RPEngine/Render/CropPass.swift`, `RPUI/Views/CropViews.swift`,
`RPUI/Model/EditorModel+Crop.swift`.

## Quyết định

- Khung cắt nằm trong `EditState.perImage["crop"]`: số lần xoay 90°, góc nghiêng, tâm và kích thước tính theo phần của
  ảnh. Nằm ở `perImage` nên preset và dán thiết lập không bao giờ đụng tới.
- **Render graph không biết có khung cắt.** Mặt, mask, cọ, vết tẩy đều giữ toạ độ trên ảnh gốc. Cắt là bước cuối: canvas
  lấy mẫu qua một phép biến đổi khi hiện hình, file xuất và thumbnail chạy `CropPass` sau graph, trước resize. Kéo khung
  cắt vì vậy không chạy lại graph.
- `CropFrame` là chỗ duy nhất đổi toạ độ giữa ảnh và phần đang hiện. Click, cọ, khung mặt đều đi qua đó.
- Khung cắt luôn thẳng, ảnh xoay phía sau. Góc nghiêng làm hở góc thì khung tự co lại **khi vẽ**, kích thước người dùng
  chọn vẫn được lưu, nên trả góc về 0 là khung về như cũ.
- Không nghiêng thì chép nguyên pixel. Có nghiêng thì nội suy bicubic, vì bilinear làm mềm tóc và lông mi.
- Cắt nhiều ảnh cùng lúc là một nút riêng trong bảng cắt, không gộp vào dán thiết lập. Ảnh cùng hình dạng nhận y hệt;
  ảnh khác chiều dọc ngang chỉ nhận tỉ lệ.

## Hệ quả

- Ảnh chưa cắt xuất ra y như trước, `ExportLedger.renderVersion` không đổi.
- Histogram vẫn tính trên cả ảnh, không phải riêng phần giữ lại.
- Thanh "Làm thẳng" đi ±15°, tài liệu lưu được tới ±45°.
- iPhone hiện và xuất đúng khung cắt nhưng chưa có công cụ để cắt.
