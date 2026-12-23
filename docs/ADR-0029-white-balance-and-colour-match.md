# ADR-0029: Cân bằng trắng tự động, chấm điểm trắng và khớp màu theo ảnh mẫu

2026-12-23. Code: `RPEngine/Render/ColorMatch.swift`, `RPUI/Model/EditorModel+Light.swift`,
`RPUI/Views/LightControls.swift`.

## Quyết định

- Cả bốn nút (Tự động, As Shot, Chấm điểm trắng, Khớp màu) chỉ ghi ba thanh có sẵn: Nhiệt độ, Sắc độ và,
  riêng khi khớp theo da mặt, Phơi sáng. Không có dữ liệu mới trong `EditState`, mỗi ảnh là một bước hoàn tác.
- Luôn đo trên **ảnh gốc**, nên chạy lại không làm kết quả trôi đi.
- Ảnh mẫu được hiểu là "như nó đang hiện": màu đo trên gốc được nhân với ba thanh ánh sáng của chính ảnh mẫu.
  Các thanh khác (tương phản, HSL…) không được khớp; muốn giống cả phần đó thì dán thiết lập trước, khớp màu sau.
- Đo hết mọi ảnh rồi mới ghi, nên bấm "Dừng" giữa chừng không để lại project dở dang.

## Cách tính

Sắc độ chỉ nhân kênh lục, nên tỉ lệ đỏ/lam chỉ phụ thuộc Nhiệt độ và tăng đều theo nó: chia đôi để tìm
Nhiệt độ, sau đó Sắc độ và Phơi sáng có công thức trực tiếp. Phép thuận trùng bước 2 của `ColorShaders.metal`.

Màu xám của cảnh: khởi đầu bằng shades-of-grey (p = 6), rồi lặp trên các pixel gần xám, bỏ mặt, cổ, tóc, và
giảm trọng số vùng tối. Khi khung hình có quá ít vùng xám thì ước lượng lùi về As Shot và ảnh được báo "nên xem lại".

## Vì sao mặc định là "Toàn ảnh" chứ không phải "Da mặt"

Đo trên 10 ảnh ARW thật (a6300, cùng một người, một buổi, nhiều nền). Khớp theo da làm váy trắng và trời ngả hồng
ở các ảnh nắng gắt hơn, vì da sáng vốn nhạt màu hơn: Nhiệt độ bị đẩy tới +39 và Sắc độ tới +94 dù máy
không lệch màu. Khớp theo toàn ảnh giữ trong khoảng −3…+5 và −13…+18.
"Da mặt" vẫn có ích khi cùng người, cùng ánh sáng: với ám màu nhân tạo trên cùng khung hình, sai lệch da
từ ΔE 6–29 còn 0–2,5.

## Giới hạn đã đo

- Ám màu nhân tạo, khớp toàn ảnh, sai lệch màu da còn lại: phần lớn 0,3–5; nhưng với ám lạnh nặng (trên ΔE 20)
  ở ảnh toàn cây cỏ hoặc cận mặt thì gần như không sửa được (20–27). Khi đó dùng chấm điểm trắng hoặc "Da mặt".
- Ngưỡng tin cậy (0,04–0,09) chỉnh theo đúng 10 ảnh này, trong đó chỉ một ảnh ước lượng sai. Cần thêm nhóm ảnh thật bị lệch
  màu, nhất là trong nhà và đèn huỳnh quang.
- Kênh bị cháy trong ảnh gốc không khôi phục được, nên trời cháy vẫn còn ngả màu.
- Số Kelvin vẫn tính từ mốc 6500K (ADR-0023). As Shot đưa hai thanh về 0, không hiện số Kelvin thật của máy.
- Khớp cả phong cách màu (tương phản, tông vùng sáng/tối, từng dải màu) chưa làm, cần tone curve và split toning.
- Chưa chạy trên iPhone. iPhone có mọi nút trừ chấm điểm trắng.
