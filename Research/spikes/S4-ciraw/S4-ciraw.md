# S4 — CIRAWFilter trên ARW a6300 (2026-12-23)

**Kết luận: go trên Mac.** Phơi sáng, Nhiệt độ và Sắc độ của file RAW nên đi vào `CIRAWFilter`
thay vì nhân lên ảnh đã tráng. iPhone chưa đo.

Máy: MacBook Pro M1 Pro, 16 GB. Dữ liệu: 10 file ARW trong `Research/data`.

## App đang làm gì

Trên macOS, ImageIO **có tráng mosaic** (6000×4000, 16 bit ở cỡ gốc, 8 bit ở preview 2048 px),
không phải lấy JPEG nhúng. Ảnh ra đã bị cắt ở mức trắng, nên thanh Phơi sáng và Vùng sáng không còn gì để cứu.
Trên iOS, ImageIO trả preview nhúng (xem `ExportRenderer`).

## Số đo

| | ImageIO (hiện tại) | CIRAWFilter |
|---|---|---|
| Tráng 2048 px | 302–331 ms (lần đầu 640–803) | 270–319 ms (lần đầu 343–369) |
| Tráng 6000 px | 587–1089 ms | 354–460 ms |
| Đổi Phơi sáng / Nhiệt độ, 2048 px | — | p50 2 ms, p95 4–6 ms |
| Đổi Phơi sáng / Nhiệt độ, 6000 px | — | p50 8–9 ms, p95 10–11 ms |

Độ trễ thanh trượt đo với một `CIRAWFilter` giữ lại và `cacheIntermediates: true`; tắt cache thì 34 / 73 ms.
Bộ nhớ của cache chưa đo.

- **Mặc định trùng nhau:** lệch trung bình 0,02–0,05 / 255 trên cả 10 file.
- **Vùng cháy:** kéo −2 EV, gradient trung bình trong vùng ImageIO đã cắt cao hơn 1,5–9,5 lần. 4 file có vùng cháy
  đáng kể (5146, 5239, 5259, 5327: 0,4–7,6 % khung) là 2,9–9,5 lần. File có dưới 0,1 % vùng cháy thì tỉ lệ ít ý nghĩa.
- **Cân bằng trắng:** tráng sai nhiệt độ rồi sửa sau bằng hệ số nhân từng kênh *tốt nhất có thể* vẫn lệch so với
  tráng đúng: trung bình 1,5–2,4 / 255 khi lệch 12 % (3 file), 4,7–10,2 / 255 khi lệch 35 % (10 file).
- `extendedDynamicRangeAmount` giữ được chi tiết trên mức trắng nhưng làm sáng cả vùng sáng, nên không thay thẳng vào được.

## Giới hạn

- Cột ImageIO sau −2 EV là phép nhân tuyến tính mô phỏng, không phải ảnh qua `ColorRenderNode`.
- Chỉ một dòng máy (a6300), 10 ảnh đều chụp đúng sáng.
- iPhone: chưa đo thời gian, bộ nhớ.

## Nếu nối vào app

1. Preview, thumbnail và export phải cùng một đường, nếu không ảnh xuất sẽ khác canvas.
2. Ảnh RAW đã chỉnh Phơi sáng / Nhiệt độ sẽ đổi màu. Cần đánh dấu phiên bản tráng theo từng ảnh.
3. Phơi sáng, Nhiệt độ của preset vẫn nằm ở lớp màu (ADR-0030); chỉ phần chỉnh riêng của ảnh đi vào RAW.
4. As Shot có thể hiện số Kelvin thật (`neutralTemperature`).
5. Auto WB, Khớp màu và chấm điểm trắng đang giải theo mô hình nhân sau tráng, phải kiểm lại.

## Chạy lại

`swiftc -O <file>.swift -o <bin>`; `decode_time` và `slider_latency` nhận một ARW. `dump_planes <arw> <thư mục>/o/<tên>` rồi
`analyse.py` đặt cạnh thư mục `o/` (cần numpy, tên file 8 ký tự).
