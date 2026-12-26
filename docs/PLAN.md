# Retouch Pro App — Plan macOS + iOS (slider retouch, preset, batch; tethering đã bỏ 2026-09-30)

## Context

Hôm qua (03/09/2026) đã xong **Retouch Pro panel UXP cho Photoshop** tại
`/Users/duynguyen/Documents/Claude/Projects/panelpts`. Hôm nay làm **app độc lập** cho macOS + iPhone,
cùng loại Evoto / Xingtu / Meitu:

- Import ảnh từ Files, Photos, thẻ nhớ / máy ảnh cắm USB. ~~Tethered import~~ — **đã bỏ 2026-09-30** (xem §Phase 4).
- **Project** cho mỗi buổi chụp. Chỉnh tấm đầu → lưu **preset** → các tấm sau tự áp.
- Chỉnh bằng **thanh trượt** (mịn da, mượt tóc, bóp mặt, mắt to, trắng răng…), không phải nút 1‑click.
- **Batch edit** + export hàng loạt.

Đã chốt với user (không hỏi lại):
- **UI theo chuẩn Evoto**: filmstrip trái, canvas giữa, panel slider phải, thanh preset trên.
- **Swift/SwiftUI native**, một codebase macOS + iOS (iPhone) — **iPadOS đã bị loại bỏ khỏi phạm vi triển khai**
  (2026-09-11, xem §0.2). Không Flutter.
- **AI on-device only**, không server.
- Máy ảnh **Sony a6300** (micro‑USB).
- App **chạy local, không lên App Store** → không cần entitlement phân phối, không cần App Review.
- **Tethering là thách thức kỹ thuật → đẩy xuống Phase 4**, làm xong editor + preset + batch trước. Lý do ở §1.1.
  **2026-09-30: user bỏ hẳn Phase 4 (tethering)** — §1.1 chỉ còn là tài liệu lịch sử.

Thư mục dự án: `/Users/duynguyen/Documents/Claude/Projects/retouchProApp` (trống). Môi trường: macOS 26.3, Xcode 26.2.

---

## 0.1 Cập nhật phạm vi (2026-09-04) — iPad tạm pending

User quyết định: **các feature/kiểm chứng liên quan tới iPad tạm thời pending, chỉ tập trung macOS + iOS (iPhone)**
giai đoạn này. Đã dọn khỏi §3 (Phases) và §5 (Verification): tiêu chí hiệu năng "trên iPad A-series" đổi thành
"trên iPhone"; spike S5 (MTP import qua adapter trên iPad) và Phase 4's iPad Wi-Fi spike (T2) / Mac-làm-cầu-cho-iPad
đã bỏ khỏi kế hoạch hiện hành. §1 (feasibility research gốc) và §4 (user prep) giữ nguyên làm tài liệu lịch sử —
không phải nội dung phase đang thực thi.

App vẫn multiplatform (không xoá target iPadOS khỏi Xcode project) — chỉ là không còn build/test/đo hiệu năng trên
iPad trong giai đoạn này. Khi user báo tiếp tục iPad, thêm lại các tiêu chí/spike này và đổi destination test về
iPad (A16) hoặc thiết bị thật.

## 0.2 Cập nhật phạm vi (2026-09-11) — loại bỏ hẳn iPadOS

**Ghi đè §0.1**: không còn là "tạm pending" nữa — user quyết định **loại bỏ hẳn việc triển khai trên iPadOS**
khỏi dự án. Khác §0.1 (chỉ dừng build/test, giữ nguyên target trong Xcode để bật lại dễ), lần này đã sửa trực
tiếp cấu hình Xcode:
- `RetouchPro.xcodeproj/project.pbxproj`: `TARGETED_DEVICE_FAMILY` đổi từ `"1,2"` (iPhone+iPad) thành `1`
  (chỉ iPhone) ở cả 2 target (`RetouchPro`, `RetouchProAppTests`) × 2 config (Debug/Release); xoá
  `INFOPLIST_KEY_UISupportedInterfaceOrientations_iPad` (không còn ý nghĩa khi device family không có iPad).
  Đã xác nhận `xcodebuild -list` vẫn parse project bình thường sau khi sửa.
- `Package.swift` của các package con **không cần sửa** — SPM không phân biệt iPadOS/iPhone, chỉ khai
  `.iOS(.v18)` chung; giới hạn iPad nằm hoàn toàn ở build setting của app target.
- Toàn bộ comment trong code nhắc riêng "iPadOS"/"A-series iPad" (RPEngine, RPImport, App target, bench test
  labels) đã đổi thành "iOS"/"iPhone" cho khớp — không có nhánh code nào thật sự rẽ theo iPad riêng (mọi API
  dùng đều annotate chung `ios(...)`, không có `#if targetEnvironment(...)` nào phân biệt iPhone/iPad), nên đây
  thuần là sửa chữ, không phải sửa logic.
- **Target hiệu năng thấp nhất đổi từ "iPad A-series" sang "iPhone"** — không có tier iPad nữa. Số đo hiệu năng
  đã ghi trong các ADR trước đây (30 fps preview, export 5-8s...) giữ nguyên làm bar, chỉ đổi phần cứng tham
  chiếu; không cam kết một model iPhone cụ thể, giữ nguyên cách dự án đang làm ("máy nào có sẵn" — hiện là
  "IphoneDuy").
- `.claude/agents/coder.md`/`reviewer.md` đã cập nhật theo (không còn nhắc iPadOS/A-series iPad).
- Các phần lịch sử thuần tuý (§1 feasibility research gốc, §4 user prep, §6 Nguồn) **giữ nguyên không sửa**,
  đúng quy ước đã có ở §0.1 — chúng ghi lại nghiên cứu/chuẩn bị của thời điểm còn tính iPad vào scope, không
  phải nội dung đang thực thi. Đọc chúng với hiểu biết rằng iPad không còn trong phạm vi.

---

## 1. Đánh giá tính khả thi

### 1.1 Tethering (bấm chụp trên máy → ảnh tự vào app) — kết luận và lý do dời phase

| Platform | Đường kỹ thuật | Khả thi |
|---|---|---|
| **macOS** | `IOUSBHost` (macOS 10.15+) mở a6300 ở chế độ PC Remote → tự viết PTP + **Sony SDIO extension** (handshake `0x9201/0x9202/0x9209`, event `0xC201`, handle `0xFFFFC001`, theo libgphoto2) → `GetObject` JPEG/ARW. Fallback `ImageCaptureCore.requestSendPTPCommand`. | ✅ Khả thi, không cần entitlement vì chạy local. Rủi ro: a6300 có timeout/kém ổn định (gphoto bug #1038); phải xác minh bấm chụp trên body có phát event. |
| **iPad A‑series / iPhone qua cáp** | `IOUSBHost` **không có trên iPadOS**. `USBDriverKit` chỉ chạy **iPad M‑series**. `ImageCaptureCore` trên iOS **chặn vendor PTP** (`ICReturnPTPNotAuthorizedToSendCommand`), mà Sony bắt buộc vendor handshake (chế độ MTP thì máy không cho chụp). | ❌ **Không làm được native** với iPad hiện tại. |
| **iPad / iPhone qua Wi‑Fi** | Sony Camera Remote API (app Smart Remote Embedded có sẵn trong a6300; PlayMemories đóng 08/2025 nhưng app trong máy vẫn chạy) qua thư viện **Rocc** (Swift, MIT); hoặc PTP/IP port 15740. | ⚠️ Khả thi, cần xác minh trên máy: bấm chụp body có đẩy ảnh, tải được **file gốc** hay chỉ 2 MP. |
| **iPad qua Mac làm cầu** | Mac tether USB → thư mục project chia sẻ (LAN / iCloud Drive) → iPad tự nhận ảnh mới. | ✅ Đơn giản, tận dụng đường Mac. |
| **CascableCore** (SDK thương mại, binary, license key, giá liên hệ) | a6300 hỗ trợ USB + Wi‑Fi trên iOS. | Dự phòng nếu muốn cáp trực tiếp vào iPad A‑series. |

→ Tethering không có đường "chuẩn hoá" nhanh cho iPad A‑series, và Mac cần viết PTP stack riêng. **Dời sang Phase 4**, sau khi workflow import thủ công + preset + batch đã chạy. Trong lúc đó, **import từ máy ảnh cắm USB ở chế độ MTP** (không vendor command, ImageCaptureCore hỗ trợ cả Mac và iPad) và **đọc thẻ nhớ qua card reader** đáp ứng được workflow "chụp một loạt → cắm → đổ vào project → auto preset".

### 1.2 Phân tích khuôn mặt / phân vùng

| Nhu cầu | Giải pháp on-device | Khả thi |
|---|---|---|
| Phát hiện mặt | Apple Vision `DetectFaceRectanglesRequest` | ✅ |
| Landmark dày cho reshape | Vision 76 điểm không đủ → **MediaPipe Face Landmarker 478 điểm** convert TFLite → **Core ML** (MediaPipe Tasks không hỗ trợ macOS) | ✅ cần tự convert + kiểm chứng |
| Face parsing 19 lớp (da, tóc, mắt, lông mày, môi, răng, cổ) | **BiSeNet CelebAMask‑HQ → Core ML** | ✅ |
| Mask da toàn thân | **Port `skincore.js` → `SkinCore.swift`/Metal** + Vision person segmentation | ✅ tái sử dụng trực tiếp |
| Body pose | Vision body pose | để sau |

### 1.3 Thuật toán slider

| Slider | Thuật toán | Khả thi |
|---|---|---|
| Mịn da giữ texture | Guided filter + high-pass giữ lỗ chân lông × skin mask | ✅ |
| Đều màu da, khử đỏ, khử bóng dầu, Auto D&B | Port từ `commands.js` sang Metal | ✅ |
| Bóp mặt, gò má, cằm, mũi, mắt to, miệng, môi | Mesh warp **Moving Least Squares** từ 478 landmark; slider = delta tương đối theo face width → chuyển sang ảnh khác được | ✅ |
| Sáng mắt, trắng răng | mask parsing + curve cục bộ | ✅ |
| Xoá mụn tự động | DoG blob → PatchMatch heal; LaMa Core ML cho vùng lớn (~200 MB, ~2 s) | ⚠️ trung bình |
| Mượt tóc / tóc con bay | detect sợi + inpaint; detect khó | ⚠️ sau |
| Lấp chân tóc, thêm tóc | generative | ❌ bỏ |
| Makeup | mask + blend, tái dùng bảng màu panel | ✅ |
| Color (exposure, WB, curves, HSL, LUT) | Core Image + kernel | ✅ |
| Background blur / clean | segmentation + blur/inpaint | ⚠️ sau |

### 1.4 Hiệu năng & RAW
- a6300 24 MP ARW: `CIRAWFilter` decode được. Preview 2048 px, export full-res, RGBA16Float.
- **iPad A‑series** là target hiệu năng thấp nhất: preview phải đạt ≥ 30 fps ở 1536–2048 px; export 24 MP chấp nhận 5–8 s; landmark/parsing chạy 1 lần/ảnh, cache theo hash; Core ML model chọn bản nhỏ (parsing 512 px).

---

## 2. Kiến trúc

```
retouchProApp/
  RetouchPro.xcodeproj        1 app target multiplatform (macOS 15+, iOS 18+ — iPhone only), ký Development, chạy local
  App/                        entry, DI, scenes
  Packages/
    RPCore/     Project, Shot, EditState (Codable JSON), Preset, ProjectStore (.rpproj bundle)
    RPVision/   FaceAnalyzer: Vision → CoreML 478 landmarks → CoreML face parsing → SkinCore → FaceAnalysis cache
    RPEngine/   RenderGraph Metal+Core Image: Decode → Color → Skin → Warp(MLS) → Eyes/Teeth → Makeup → Output;
                PreviewRenderer, ExportRenderer, BatchQueue
    RPImport/   FilesImporter, PhotosImporter, MTPCameraImporter (ImageCaptureCore: liệt kê + tải file, cả Mac & iPhone),
                FolderWatcher (theo dõi thư mục → auto import; dùng cho card reader và cho Mac‑làm‑cầu)
    RPUI/       SwiftUI: ProjectsView, EditorView (Filmstrip / Canvas / SliderPanel / PresetBar), BatchExportView, PresetManager
    RPTestKit/  golden images, eval harness mask/landmark, bench
  Research/     spikes, ảnh test, ground truth, bench (tiếp nối research/ của panelpts)
  docs/         ADR, spec preset JSON, danh sách slider
```

Nguyên tắc:
- **EditState** JSON thuần; **Preset** = EditState bỏ trường theo ảnh. Reshape lưu delta tương đối theo face width, skin/makeup theo mask → áp sang ảnh khác không cần chỉnh lại.
- Render **non-destructive**, originals bất biến.
- Quy tắc "measure before ship" của user (từ panelpts): thuật toán mask/landmark có flag + harness đo, có control, đọc file chẩn đoán không đoán từ screenshot.
- Tái sử dụng `panelpts/RetouchProUXP`: `skincore.js` → `SkinCore.swift` (đối chứng bit-exact bằng `research/eval.js`), logic `commands.js` → Metal kernel.

---

## 3. Phases

### Phase 0 — Spike kỹ thuật cho engine (1 tuần)

| Spike | Pass |
|---|---|
| S1 Landmark 478 → Core ML | sai số < 1 px @256 so MediaPipe Python; < 40 ms/face trên iPhone |
| S2 Face parsing BiSeNet → Core ML | IoU skin/hair/eye ≥ 0.85 trên 10 ảnh; < 150 ms trên iPhone |
| S3 Guided filter + MLS warp Metal trên 24 MP | preview 2048 px ≥ 30 fps khi kéo slider trên iPhone; export < 8 s |
| S4 `CIRAWFilter` ARW a6300 | decode < 3 s trên iPhone, 16‑bit |

Kết quả: `Research/spikes/REPORT.md`, chọn model/độ phân giải theo số đo thật.

### Phase 1 — Skeleton + Import + Project (2 tuần)

- Xcode project multiplatform + packages, `xcodebuild test` macOS và iOS Simulator.
- `.rpproj` bundle (originals/, previews/, edits/*.json, presets/).
- Import: Files, Photos (giữ RAW), drag-drop Mac, **MTP camera import** (ImageCaptureCore), **FolderWatcher** (chọn thư mục/card → ảnh mới tự vào project).
- UI khung Evoto: filmstrip (rating/flag), canvas zoom/pan, before/after, panel slider trống.

**Cập nhật (2026-09-21) — xoá ảnh khỏi project và xoá cả project, hai thao tác Phase 1 chưa từng có UI.**
User phát hiện lúc dùng thật: lỡ import sai ảnh thì không có cách nào gỡ ra khỏi project (chỉ có filmstrip để
xem, không có menu xoá), và không có cách nào xoá hẳn một project — đáng lo hơn vì mỗi ảnh import là **bản
sao đầy đủ** (`ProjectStore.addShot(copyingOriginalAt:)` copy file, không phải reference), nên không xoá được
project = không có cách nào lấy lại dung lượng trên iPhone. Đã ship cả hai, UI-only + 1 API mới trong RPCore:
- **Xoá ảnh khỏi project**: menu "Xoá ảnh khỏi dự án…" (destructive) trên mỗi ảnh trong filmstrip (Mac) và
  `PhoneLibraryView` (iOS, không có filmstrip), có alert xác nhận nói rõ "Tệp gốc vẫn được giữ trong dự án,
  không bị xoá khỏi máy" — dùng lại nguyên `ProjectStore.removeShot` đã có sẵn từ trước (cố ý không xoá file
  gốc trong `originals/`, chỉ xoá bản ghi + edit state, xem doc comment tại chỗ khai báo), chỉ thêm UI gọi vào.
- **Xoá cả project**: menu chuột phải/nhấn giữ trên card project ở màn Thư viện (`ProjectsView`), có
  confirmation dialog nói rõ đây là xoá **mọi bản sao ảnh gốc đã import**, không phải file user chọn ban đầu.
  API mới: `ProjectStore.deleteBundle()` (xoá nguyên thư mục `.rpproj`, ngoại lệ duy nhất của quy tắc "không
  bao giờ đụng `originals/`" vì đây là xoá cả bundle, không có gì dở dang để giữ lại) và
  `ProjectLibrary.deleteProject(at:)`/`ProjectsModel.deleteProject(_:)` gọi xuống nó.
- Không đổi `EditState`/format đĩa nào khác, không phải render mới — hai việc này đều là CRUD trên
  `ProjectStore`, không đụng RenderGraph/Vision. 12 test mới (`ProjectDeleteTests`, `ProjectDeletionTests`,
  5 test trong `EditorModelTests` cho remove-shot).

### Phase 2 — Vision pipeline + Slider cốt lõi (3 tuần)

- **Từ S1 (đo trên ảnh a6300 thật):** landmark model tự nó đạt 0.193 px @256 (< 1px, dư 5×), nhưng pipeline
  full (Vision face detector → crop → landmark) rớt xuống 1.399 px vì ROI của Vision lệch box/xoay so với
  BlazeFace nhiều hơn trên ảnh chân dung thật (đủ mọi góc nghiêng) so với ảnh Wikimedia thẳng mặt dùng để
  calibrate ban đầu — chi tiết `Research/spikes/S1-landmark/S1-landmark.md` §4a, `docs/ADR-0005`. **Bắt buộc**:
  convert thêm `blaze_face_short_range.tflite` (cùng script `convert_tflite_to_coreml.py`), dùng 2 giai đoạn
  (Vision định vị mặt thô → crop quanh mặt → BlazeFace ra ROI chuẩn → landmark mesh) thay vì đưa thẳng box của
  Vision vào landmark model.
- **Từ S2 (face parsing, đo trên CelebAMask-HQ + ảnh a6300 thật):** IoU da 0.94, tóc 0.94 — pass. IoU mắt 0.84,
  hụt 0.01 so bar 0.85, xác nhận là giới hạn cố hữu của model gốc (không phải lỗi convert — bản PyTorch gốc cũng
  chỉ 0.8401) trên vật thể nhỏ (mắt trung bình 1365px/262144px). Quyết định: chấp nhận, dùng feathered mask cho
  slider mắt (sáng mắt, trắng lòng trắng) thay vì mask cứng. Dataset **không có lớp răng riêng** (`mouth` = khoang
  miệng) → slider trắng răng phải suy ra từ **độ sáng (luminance)** trong vùng `mouth`, không dùng mask parsing.
  Chi tiết `Research/spikes/S2-face-parsing/S2-face-parsing.md`, `docs/ADR-0006`.
- **Từ S3 (guided filter + MLS warp Metal, đo trên ảnh a6300 thật):** cả hai kernel đúng so với reference
  (guided filter lệch 2.1e-6 so bản CPU `Double`; MLS GPU lệch tối đa **1.11e-3 px** (preview 2048px/grid 65) / **3.34e-3 px** (export 24MP/grid 129) so CPU
  `Double`, đo trên 84-handle reshape thật, 11 ảnh a6300 (`Research/spikes/S3-guided-filter-mls/results/mls_gpu_vs_cpu.json`)). Trên M1 Pro: preview 2048 px
  guided(s=4) + warp(grid 65) = **1.84 ms → 545 fps**; export 24 MP GPU 16.4 ms, cả vòng (decode+upload+readback)
  ~187 ms. iOS Simulator: 4.11 ms preview, 17.4 ms export — **chưa đo trên iPhone thật**, giống S1/S2.
  Ràng buộc bắt buộc cho Phase 2: dùng **fast guided filter s=4** (bản exact tốn **2.3 GB** buffer trung gian ở
  24 MP → không chạy được trên iPhone), **mesh grid 65 cho preview / 129 cho export** (grid 33 rớt 45 dB ở ảnh xấu
  nhất), **lọc da trên sRGB đã gamma chứ không phải linear** (cùng ε, linear làm mịn vùng tối mạnh hơn 2.6×),
  luôn có **border anchor** cho warp, và **precompile shader** (đang compile lúc chạy, 1.8 s cold trên Simulator —
  Xcode 26 cần component Metal Toolchain tải riêng). Chi tiết
  `Research/spikes/S3-guided-filter-mls/S3-guided-filter-mls.md`, `docs/ADR-0007`.
- **Đã làm (2026-09-05), `FaceAnalyzer` 2 giai đoạn:** convert xong
  `blaze_face_short_range.tflite` → Core ML bằng chính script/pattern của S1
  (`Research/spikes/S1-landmark/convert_blazeface_to_coreml.py`; fp32 lệch **2.3e-5 px**
  so TFLite ở box top-1 @128 → conversion đúng; fp16 lệch 0.14 px nhưng end-to-end chỉ
  tốn thêm **0.001–0.002 px**, nên ship fp16). Pipeline
  Vision (box thô) → crop 3.5× quanh mặt → BlazeFace (ROI chuẩn + 2 keypoint mắt) →
  mesh 478 điểm hạ sai số từ **1.399 px xuống 0.866 px** trên 11 ảnh a6300 thật và
  0.911 → 0.858 px trên 20 ảnh stock (gộp theo số điểm: 1.084 → **0.861 px**, 14 818 điểm)
  — **đạt bar &lt; 1 px trên ảnh thật của user**. Control là chính bản chạy đã lưu của S1,
  chấm lại bằng cùng một hàm. Hệ số crop giai đoạn 2 được quét 6 giá trị × 2 tập ảnh,
  cực tiểu gộp ở **3.5** (3.0 xếp nhì 0.875 px, 1.5 tệ nhất 0.990 px). ROI cho mesh dùng
  **1.5 của MediaPipe**, *không* dùng `FaceCrop.visionBoxScale` = 1.40 (1.40 là hiệu chỉnh
  cho box của Apple, dùng cho box BlazeFace là trừ hai lần). Crop parsing lấy từ box
  BlazeFace, khung CelebA (1.87× × 0.544) và **xoay chuẩn theo roll của ROI** →
  parts-present **11/11 ảnh a6300** (S2 tốt nhất 10/11), 19/20 ảnh stock. Số liệu:
  `Research/phase2/face-analyzer/results/summary.json`, `docs/ADR-0008`.
  Trên Mac M-series (2691 px, `.all`): Vision 15.2 ms + BlazeFace 7.6 ms + mesh 4.2 ms +
  parsing 9.2 ms = **36.4 ms/ảnh**; cache hash: cold 46.7 ms → warm **0.052 ms** (896×),
  3 request song song cùng key chỉ chạy 1 lần (`Research/bench/p2-face-analyzer-*.json`).
  **Chưa đo trên iPhone thật** — giống S1/S2. Ghi chú: `DetectFaceRectanglesRequest`
  của Apple **không chạy được trên iOS 26 Simulator** (`Vision Code=9`), nên có
  `FaceAnalyzer.analyze(_:visionBoxes:)` để caller (và test iOS) tự cấp box giai đoạn 1.
- `FaceAnalyzer` → `FaceAnalysis` (landmarks 478, mask skin/hair/eyes/lips/brows/mouth/neck),
  cache theo hash — **xong**, sau flag mặc định tắt `RPVisionFeatureFlags.faceAnalyzer`
  (+ `blazeFaceShortRange`). Cache key = `Shot.contentHash` (RPImport đã tính sẵn) +
  vân tay options; LRU 24 entry trong `actor`, request trùng key chạy chung 1 `Task`.
  `FaceAnalysis` **không có mask "răng"** (CelebAMask-HQ không có lớp răng): chỉ có
  `ParsedFace.mouthInterior()`, slider trắng răng phải suy từ luminance trong đó.
  Mask quanh mắt/môi/lông mày bắt buộc dùng `ParsedFace.feathered(_:)`
  (`FaceParsingGroup.requiresFeatheredMask`), không dùng mask cứng — IoU mắt 0.84 là
  sai số biên ±1 px (S2 §4). Feather 512² tốn 4.1 ms trên CPU → RPEngine nên làm trên GPU
  khi nối slider mắt.
- **Đã làm (2026-09-05), `RenderGraph` + nhóm slider "Da":** đưa 2 kernel của S3 lên
  API sản phẩm trong RPEngine. `RenderNode` (`name`/`stage`/`isActive`/`prewarm`/`encode`)
  sắp theo đúng thứ tự §2 (`color → skin → warp → eyesTeeth → makeup`) nên thứ tự đăng ký
  không đổi được ảnh; slider = 0 thì node **không dispatch, không cấp phát**, EditState rỗng
  chỉ copy nguyên ảnh (bit-exact). Giữ nguyên ràng buộc bắt buộc của S3: guided filter
  **s = 4**, lưới **65 preview / 129 export**, lọc trên **sRGB đã gamma**, shader
  **precompile** qua `RenderGraph.prewarm()` (2 file `.metal` nối lại, vẫn **1 lần compile/tiến
  trình**). RPEngine **vẫn không import RPVision**: seam là value type thuần
  `FaceRenderInput`/`RenderMask` (bytes + affine), đúng hình dạng `ParsedFace.feathered(_:)`
  + `CropRegion.outputToImage` trả ra; adapter nằm ở app target
  (`App/FaceAnalysisRenderBridge.swift`) vì `FaceAnalysis` kéo theo Core ML — bridge này có
  test riêng (`RetouchProAppTests`, target không `TEST_HOST`, 11 test) sau khi review vòng 1
  phát hiện nó chưa test. Mọi bán kính là **phân số theo face width** (mịn da 0.030×, blur
  lớn 0.150×) → preset chuyển được giữa các ảnh. 8 slider Da chạy trong **1 pass composite**
  trên 2 lớp mờ: `base` = guided filter (giữ biên) và `low` = chính guided filter với
  **ε = 1e6**, tức double box blur (test đo lệch 3.1e-7) — không viết kernel blur thứ hai.
  "Giữ texture" là **modifier** của "Mịn da", ở 100 thì triệt tiêu đúng bằng ảnh gốc, nên
  không tính vào `isIdentity`. Golden PSNR so `SkinReference` (bản CPU `Double` viết từ đặc
  tả, độc lập code path nhưng cùng thứ tự bước với shader nên chỉ bắt lỗi transcribe, không
  bắt lỗi công thức chung — như `SpikeS3Support` ở S3): **toàn node 79.0 dB**, riêng
  composite 151.8 dB, từng slider 151.5–189.0 dB, mask lệch tối đa 2.4e-3 — **vượt bar 45
  dB**. Tốc độ trên M1 Pro, ảnh a6300 thật (4000×6000): preview 2048 px đủ 8 slider
  **3.22 ms → 311 fps**, chỉ mịn da 1.66 ms → 602 fps; 24 MP **33.8 ms** (bar là 8 s). iOS
  Simulator: 4.76 ms preview / 35.2 ms export — **chưa đo trên iPhone thật**, giống
  S1/S2/S3/FaceAnalyzer. Bộ nhớ scratch 24 MP là **552 MB** (base 192 + low 192 + guided
  144 + mask 24 MB, đã verify bằng tay; cấp phát lười nên sửa mình mịn da chỉ tốn 360 MB) —
  số phải kiểm lại trên máy thật trước tiên. Ba slider ship bản **đơn giản nhất-mà-đúng và có
  ghi rõ giới hạn**: *Quầng thâm* nâng mọi vùng tối cục bộ trong mask da chứ chưa giới hạn
  quanh hốc mắt; *Nếp nhăn* lấp nửa âm của high-pass nên không phân biệt được nếp nhăn với
  sợi tóc/lông mi; *Khử đỏ* dùng `R − (G+B)/2` so mức trung bình cục bộ chứ không dùng bảng
  Selective Color của `commands.js`. Sau flag mặc định tắt `RPEngineFeatureFlags.skinSliders`
  (+ `.guidedFilter`) — bản thân `RenderGraph` không có flag riêng, tắt hết các nhóm slider thì
  graph rỗng, chỉ copy nguyên ảnh (không throw). Review vòng 1 bắt được 2 lỗi phải sửa (blit sai định
  dạng texture khi passthrough; `SkinRenderNode.cache` cứng subsample của preview thay vì
  theo request — giờ `GuidedFilter` có `precondition` chặn lệch resources/options) — cả hai
  đã sửa và có regression test, review vòng 2 **PASS**. Số liệu:
  `Research/bench/p2-skin-{macos,ios-simulator}.json`, `Scripts/bench-skin.sh`, `docs/ADR-0009`.
- **Đã làm (2026-09-06), nhóm slider "Mặt" + `WarpRenderNode`:** đưa kernel MLS của S3 lên
  API sản phẩm ở `RenderStage.warp`. 15 slider (Bóp mặt, Gò má, Hàm, Cằm, Trán, Thái dương,
  Mũi thu nhỏ/sống/đầu, Mắt to/khoảng cách/nghiêng, Miệng to/cười, Môi đầy) 0–100, mặc định 0,
  ở 0 là **bit-exact** (đo). Toàn bộ toán slider nằm trong `FaceReshape` — hàm **thuần**, không
  Metal, test không cần GPU. Hệ trục là của chính khuôn mặt (gốc `p[10]`, trục `p[10]→p[152]`):
  theo **roll** đã verify chính xác (bất biến dưới xoay mesh 0.4 rad). Theo **yaw thì mới quan
  sát, chưa validate** — tỉ trọng má trái dao động 0.480–0.683 trên 11 ảnh thật (0.5 là chính
  diện) nên khung có phản ứng theo pose, nhưng đúng bao nhiêu thì **chưa đo được** vì không có
  ground-truth head pose. (Review vòng 1 bắt lỗi: claim cũ "tổng hai má đúng bằng 1 ⇒ xử lý đúng
  yaw" là ngộ nhận — tổng đó luôn ≈1 kể cả ảnh gần như chính diện `DSC05259` (+0.4998/−0.5000),
  sai số tổng chỉ 1.6e-3 trên cả 11 ảnh, nên không phân biệt được đúng/sai yaw; đã rút lại claim.)
  Mọi biên độ là **phân số của face width** hoặc gain không thứ nguyên →
  `f(k·landmark, k·faceWidth) == k·f(landmark, faceWidth)` **chính xác** (test ở k = 0.25/1/3.7/11,
  sai số < 1e-9×faceWidth) — đây chính là điều kiện §2 để preset chuyển được giữa các ảnh và
  giữa preview 2048 px với export 24 MP. Quy tắc handle: mỗi slider góp **cả vùng** của nó, kể cả
  điểm trọng số 0 (thành neo identity) — nhờ đó "Môi đầy" ghim vòng môi trong (môi dày lên mà
  khoang miệng không mở ra) và "Bóp mặt" không kéo thái dương vào. Danh sách index môi và mũi
  **không lấy theo trí nhớ** mà chọn từ `(t, u/faceWidth)` đo trên 11 mesh a6300 thật: loại
  candidate 275 vì đổi dấu trên 4/11 ảnh, loại candidate 457 vì tuy không đổi dấu nhưng nằm sát
  trục giữa gấp 5× so điểm cánh mũi tệ nhất đã chọn (nhiễu landmark có thể lật dấu); luật vùng
  hình học đã thử và bỏ (nó gom 60–110 điểm má). Kiểm hình học 11 ảnh: oval bao ≥ 0.941 landmark
  còn lại, vòng môi trong nằm trong vòng ngoài 20/20 ở 11/11 ảnh, hai cánh mũi và hai mắt luôn
  nằm khác phía trục giữa, 10/10 điểm iris nằm trong mắt của nó (iris gán theo **khoảng cách**,
  không theo tên "left/right" của MediaPipe; chiều nghiêng mắt cũng suy ra từ hình học). Giữ
  nguyên ràng buộc S3: lưới **65 preview / 129 export**, **luôn có border anchor** (4/cạnh → 166
  control point cho cả nhóm), `similarity`, α = 2; **không thêm file `.metal` nào** (3 hàm shader
  đã có từ S3, vẫn 1 lần compile/tiến trình). Vì warp là biến dạng hình học nên golden có **3
  tầng**: (1) grid solve GPU so CPU `Double` lệch **1.52e-3 px** (65, +37% so S3's 1.11e-3 do
  gần gấp đôi handle — 84→150) / **3.29e-3 px** (129, −1.5% so S3) trên 11 mesh thật, vẫn dưới
  bar 0.01 px 6.6×/3.0×; (2) **round-trip landmark** qua lưới lệch tối đa 3.55 px =
  **0.0067×faceWidth** (65) / 2.62 px = 0.0043 (129), trung bình 0.50 / 0.20 px — đây là sai số
  của **lưới**, không phải của node, và 129 chỉ tốt hơn 65 khoảng 1.4× vì α = 2 làm trường biến
  thiên gắt quanh handle; (3) ảnh render so `WarpReference` (bản CPU `Double` tự raster lại
  chính lưới đó) **82.7 dB**, lệch tối đa 1.8e-3 — vượt xa bar 45 dB. Tốc độ M1 Pro, ảnh a6300
  thật: preview 2048² đủ 15 slider **0.88 ms → 1142 fps**; export **24 MP thật** (mesh dời vào
  khung 4000×6000 bằng `crop_rect` của manifest, crop không resample) **2.79 ms**; iOS Simulator
  2.68 ms / 4.21 ms. Bộ nhớ node chỉ là lưới: **166 kB preview / 659 kB 24 MP** (so với 552 MB
  của nhóm Da). **Chưa đo trên iPhone thật** — giống S1/S2/S3/FaceAnalyzer/Da. Ghi rõ giới hạn:
  mọi hằng số biên độ **chưa tinh chỉnh theo thẩm mỹ** (cần người xem render), α = 2 kế thừa từ
  ADR-0007 chứ chưa đo, mỗi slider chỉ **một chiều** (Cằm ngắn lại, Trán hạ chân tóc, Thái dương
  đẩy ra, Mắt khoảng cách xa ra) vì luật 0–100; bản hai chiều là quyết định UI/plan chứ không
  phải sửa `FaceReshape`. Sau flag mặc định tắt `RPEngineFeatureFlags.warpSliders`
  (+ `.mlsMeshWarp`) — cùng chuẩn không-flag-chung với nhóm Da; `RenderGraph.standard` chỉ đăng
  ký node nào có flag bật, tắt hết các nhóm thì graph rỗng (không throw). Review vòng 1 bắt 2
  lỗi phải sửa (flag `renderGraph` dùng chung giữa 2 nhóm khiến tắt nhóm này tắt luôn nhóm kia —
  đã xoá hẳn flag chung; claim yaw ở trên — đã rút lại và ghi rõ giới hạn) — cả hai đã sửa có
  regression test, review vòng 2 **PASS**. Số liệu:
  `Research/bench/p2-warp-{macos,ios-simulator}.json`, `Scripts/bench-warp.sh`, `docs/ADR-0010`.
- **Đã làm (2026-09-06), nhóm slider "Mắt/Răng" + `EyesTeethRenderNode`:** 4 slider (Sáng mắt,
  Trắng lòng trắng, Nét mắt, Trắng răng) 0–100, mặc định 0, ở 0 là **bit-exact**, ngoài mask cũng
  bit-exact (đo). Đúng hai ràng buộc bắt buộc của S2: (1) **không có lớp răng** — `RenderMaskKind`
  vẫn không có case `teeth`, "Trắng răng" suy từ **luminance + độ bão hoà trong `mouthInterior`**;
  (2) mask mắt/miệng **luôn feathered** (bridge chỉ gọi `ParsedFace.feathered(_:)`, có test mới
  trong `RetouchProAppTests`). Phát sinh thêm một quan sát: **cũng không có lớp lòng trắng**
  (`l_eye`/`r_eye` là cả khe mắt, gồm mống + đồng tử), nên "Trắng lòng trắng" dùng **cùng công
  thức** với răng, chỉ khác ngưỡng bão hoà: `weight = saturate((luma − luma cục bộ)/0.06) ×
  saturate(1 − sat/knee)`, knee **0.60 cho lòng trắng** (lỏng — lòng trắng đỏ/hồng chính là ca
  cần sửa; mống mắt đã bị loại bởi số hạng luma) và **0.40 cho răng** (chặt — đối thủ trong khoang
  miệng là môi/lợi/lưỡi đều đỏ đậm). "Trắng" = bỏ 85% chroma **giữ nguyên luma** rồi nâng 10% về
  trắng, tách vậy nên răng vàng không thành xám nâu. So với **trung bình cục bộ** chứ không phải
  ngưỡng tuyệt đối → chịu được thay đổi phơi sáng và tông da. Lớp trung bình cục bộ là **chính
  guided filter với ε = 1e6** (double box blur), bán kính **0.050×faceWidth** → không viết kernel
  blur thứ hai; cấp phát **lười**: chỉ "Sáng mắt" thì không đụng tới nó (**24 MB** thay vì 384 MB
  ở 24 MP). "Nét mắt" là **tương phản cục bộ ở cỡ con mắt, không phải sharpen mức pixel** (unsharp
  thật cần lớp blur bán kính nhỏ thứ hai = thêm 192 MB ở 24 MP) — nói rõ chứ không để tên slider
  tự hàm ý. Rút `SkinRenderNode.encodeMask` thành `MaskRasteriser` dùng chung (nhóm này cần 2
  kind), kernel `rp_skin_mask` giữ nguyên tên; golden của nhóm Da **giống hệt tới từng chữ số**
  trước/sau khi rút (79.023038843777613 dB / 151.79566853244586 dB, reviewer tự chạy lại xác
  nhận). Thêm **file `.metal` thứ 3** nhưng vẫn **1 lần compile/tiến trình** (nối vào cùng
  `makeLibrary(source:)`, dùng lại `kRPLuma` + `rp_skin_mask`). Golden 3 tầng so `EyesTeethReference`
  (bản CPU `Double` viết từ đặc tả, cùng giới hạn "chỉ bắt lỗi transcribe, không bắt lỗi công thức"
  như `SkinReference`): mask mắt/miệng lệch **2.08e-3**, composite **158.9 dB**, từng slider
  159.7–178.0 dB, **toàn node 89.9 dB** — vượt bar 45 dB. Thêm một loại số **PSNR không nói được**:
  **độ chọn lọc** trên chân dung tổng hợp có nhãn vùng (không có ground-truth răng/lòng trắng trên
  ảnh thật) — `teethWhiten=100` đổi răng 0.0249 và **lợi đúng bằng 0**; `scleraWhiten=100` đổi
  lòng trắng 0.0151 và **mống mắt đúng bằng 0** (da 3.9e-7 = vệt feather tràn khỏi ellipse cứng,
  nhỏ hơn 64 000 lần) — reviewer xác nhận số 0 này là hệ quả thật của `saturate()` khi lift bão
  hoà về 0, không phải do ảnh test dựng sẵn tương phản bằng 0. Tốc độ M1 Pro, ảnh a6300 thật
  (4000×6000): preview 2048 px đủ 4 slider **1.86 ms → 538 fps**, chỉ Sáng mắt 0.56 ms → 1779 fps;
  24 MP **19.9 ms** (bar 8 s). iOS Simulator 5.16 ms preview / 17.5 ms export — **chưa đo trên
  iPhone thật**, giống S1/S2/S3/FaceAnalyzer/Da/Mặt. Ghi rõ giới hạn: mọi hằng số (2 knee,
  0.85/0.10, gain, gamma) **suy từ vật lý chứ chưa tinh chỉnh theo mắt người**; đốm loé trên mống
  mắt và mống mắt xám/xanh sáng bị tính nhầm là lòng trắng; lòng trắng đỏ ngầu tự nó kéo trọng số
  xuống nên **sửa non đúng chỗ cần nhất**; răng trong bóng/răng kim loại bị bỏ qua. Sau flag mặc
  định tắt `RPEngineFeatureFlags.eyesTeethSliders` (+ `.guidedFilter`). **Cờ kernel `guidedFilter`
  giờ có 2 nhóm dùng chung** → `disableSkinRenderGraph()`/`disableEyesTeethRenderGraph()` chỉ tắt
  nó khi nhóm kia không còn cần (đọc chính cờ nhóm kia, **không** phải refcount đã bị bác ở
  ADR-0010 — vẫn tôn trọng cờ set tay không qua helper); nếu tắt vô điều kiện thì tái lập đúng lỗi
  cờ-chung của ADR-0010 (tắt Da làm `RenderGraph.standard()` throw cho Mắt/Răng) — có regression
  test hai chiều, review **PASS** ngay vòng 1 (không phải sửa lại). Rủi ro chưa xử lý, ghi nhận
  chứ không chặn: nếu Da (552 MB) và Mắt/Răng (384 MB) cùng bật ở export 24 MP thì cộng dồn
  ~936 MB scratch — **phải kiểm trên iPhone thật trước khi bật mặc định cả hai**. Số liệu:
  `Research/bench/p2-eyes-teeth-{macos,ios-simulator}.json`, `Scripts/bench-eyes-teeth.sh`,
  `docs/ADR-0011`.
- **Đã làm (2026-09-06), nhóm slider "Color" + `ColorRenderNode`:** node **đầu tiên** của pipeline
  (`RenderStage.color`, trước Da/Mặt/Mắt-Răng). 10 tên trong plan ship thành **18 slider** 0–100,
  mặc định 0, ở 0 **bit-exact** (đo, max abs = 0): WB tách 2 trục (`wbTemperature` ấm,
  `wbTint` sang magenta) và HSL thành **8 dải màu** (`hslRed`…`hslMagenta`) — đúng kiểu
  "Mũi (thu nhỏ/sống/đầu)" của nhóm Mặt. Mỗi slider **chỉ một chiều**, và đây là **bắt buộc chứ
  không phải chọn**: `EditSection.setSlider` **xoá** key khi đặt về 0 (đã kiểm trực tiếp trong
  `RPCore/EditState.swift`, không chỉ tin báo cáo coder), nên "vắng mặt" và "trung tính" phải là
  cùng một số; slider có dấu hoặc trung tính ở 50 sẽ làm `EditState` rỗng không còn là passthrough
  — muốn hai chiều phải sửa `Slider` ở RPCore (quyết định plan), không phải sửa node. Node này
  **không nhận `FaceRenderInput`**: color là chỉnh toàn ảnh, nên chạy được cả trên ảnh **không có
  mặt** (phong cảnh, ảnh sản phẩm). **Chọn Metal thuần chứ không dùng CIFilter** dù §1.3 ghi
  "Core Image + kernel", có **control đo thật** chứ không lý luận suông: (1) `CIColorControls`/
  `CIVibrance`/`CIToneCurve`/`CITemperatureAndTint` **không công bố công thức** nên không thể viết
  reference `Double` đạt bar 45 dB; (2) **9/18 slider không có CIFilter** (HSL theo dải, Auto D&B 2
  thang) nên vẫn phải viết kernel; (3) đo trên cùng texture, cùng tiến trình: chuỗi CI làm **9/18
  slider** (contrast+saturation chung 1 lệnh `CIColorControls`, temperature+tint chung 1 lệnh
  `CITemperatureAndTint`) tốn 1.25 ms preview / 7.64 ms 24 MP so với node này làm **18/18 slider**
  1.59 / 9.46 ms — tức **ngang nhau**, tốc độ *không* phải lý do (không claim Metal nhanh hơn; số
  9/18 này reviewer bắt được coder ghi nhầm "8/18" ở ADR/bench trước khi commit — đã sửa và chạy
  lại bench để khớp). Thứ tự 9 bước trong composite là hợp đồng, reference dựng lại từng bước:
  Auto D&B → Exposure+WB (**trong ánh sáng tuyến tính**, ngoại lệ duy nhất của
  `pixelSpace == .sRGBEncoded`, đổi hệ 1 lần cho cả 2, đã verify không rò rỉ sang slider khác) →
  Highlights/Shadows (gamma giữ hai đầu, cửa sổ theo luma) → Contrast (smoothstep) → Curves →
  Vibrance → Saturation → HSL. **Auto D&B là bản port đúng số của `autoskin.js`** (đã đối chiếu
  trực tiếp với `panelpts/RetouchProUXP/autoskin.js`+`commands.js`, không chỉ tin báo cáo): lưới
  phân tích **rộng 320**, `rBig = max(3, 0.055×320) = 18`, `rSmall = max(1, 0.012×320) = 4`,
  `k = strength/50×9`, hai đường cong khớp thành gamma **0.8091**/**1.2199** đúng với 2 điểm cong
  gốc `[128,146]`/`[128,110]`. Lưới nhỏ này là lý do node nhẹ: **2.46 MB** ở 24 MP (rẻ nhất trong 4
  nhóm — Da 552 MB, Mắt/Răng 384 MB). Hai chỗ **lệch so với `commands.js`, ghi rõ**: D&B chạy
  **toàn khung, không nhân mask da** (mask sẽ kéo tầng color — chạy *trước* tầng da — phụ thuộc
  khuôn mặt), và clamp mask upsample **sau** bilinear chứ không trước. "Curves" là cường độ một
  đường cong film cố định qua **LUT 256 ô/kênh** (không phải trình soạn knot người dùng — đổi knot
  sau này chỉ đổi dữ liệu, không đổi kernel), sai số LUT+lerp **3.8e-6**. HSL là 8 cửa sổ tam giác
  ±60° chuẩn hoá theo tổng → phân hoạch đơn vị, 8 dải cùng 100 đúng bằng Saturation 100 (lệch max
  **0.0**, có test). Golden 2 tầng so `ColorReference` (bản CPU `Double`, cùng giới hạn "chỉ bắt
  lỗi transcribe" như `SkinReference`/`WarpReference`/`EyesTeethReference`): composite **137.8 dB**,
  từng slider **143.2–168.6 dB** (3 slider = vô cực vì trên fixture chỉ đổi vùng màu phẳng), **toàn
  node 136.3 dB**, max abs 9.5e-7 — vượt xa bar 45 dB. Số **PSNR không nói được**: Highlights kéo
  đầu sáng **−0.0483**, đầu tối **đúng 0**; Shadows nâng đầu tối **+0.1059**, đầu sáng **0**; Auto
  D&B **−0.0727** đốm sáng / **+0.0738** đốm tối / **+0.0013** dốc phẳng; `hslRed` đổi mảng đỏ
  0.1162, xanh lá/aqua **đúng 0**; exposure = **+1 EV** (tỉ lệ 1.9999997 — *số cũ, nay ±5 EV /
  32.000004, xem "Cập nhật 2026-09-21" bên dưới*); WB giữ độ sáng (lệch −3.9e-4 — *nay −3.8e-3
  trên gain mạnh hơn nhiều*). Tốc độ M1 Pro, ảnh a6300 thật (4000×6000): preview 2048 px đủ 18 slider **1.59 ms →
  628 fps**, chỉ tone 0.54 ms; 24 MP **9.46 ms** (bar 8 s). iOS Simulator 3.62 ms preview / 10.0 ms
  export — **chưa đo trên iPhone thật**, giống S1/S2/S3/FaceAnalyzer/Da/Mặt/Mắt-Răng. Ghi rõ giới
  hạn: mọi hằng số **chưa tinh chỉnh theo mắt người**; mỗi slider một chiều; Auto D&B toàn khung;
  HSL chỉ có bão hoà (chưa độ sáng/xoay hue). Sau flag mặc định tắt
  `RPEngineFeatureFlags.colorSliders` — **không dùng chung cờ kernel với nhóm nào** (node sở hữu cả
  4 kernel của nó), `disableColorRenderGraph()` vô điều kiện mà không kéo nhóm khác xuống, có
  regression test hai chiều. Thêm **file `.metal` thứ 4** nhưng vẫn **1 lần compile/tiến trình**.
  Review **PASS ngay vòng 1** (không phải sửa lại — chỉ 1 gợi ý không chặn về số 8/18 vs 9/18 nêu
  trên, đã sửa trước khi commit). Số liệu: `Research/bench/p2-color-{macos,ios-simulator}.json`,
  `Scripts/bench-color.sh`, `docs/ADR-0012`.
- **Đã làm (2026-09-07), preview realtime `MTKView` + chọn mặt trên canvas:** đưa `RenderGraph`
  lên màn hình thật, panel chuyển từ 45 dòng disabled thành **45 slider chạy thật** (Da 8, Mặt 15,
  Mắt/Răng 4, Color 18), key lấy thẳng từ `*Sliders.Key.all` của RPEngine nên UI không lệch tên với
  node. `LivePreviewRenderer` (RPEngine) giữ ảnh trên GPU: **upload 1 lần/ảnh**, kéo slider chỉ chạy
  graph, zoom/pan chỉ chạy pass `rp_preview_present` (file `.metal` **thứ 5**, chỉ đặt/thu phóng,
  không có toán retouch, vẫn **1 lần compile/tiến trình**). Drawable `bgra8Unorm` + colorspace sRGB
  — **không phải `_srgb`** (giá trị đã gamma sRGB theo ADR-0007, `_srgb` sẽ encode lần hai làm ảnh
  bạc màu); preview hiển thị 8-bit, pipeline sau nó vẫn 16F, export (Phase 3) đọc texture chứ không
  đọc drawable. Bằng chứng chính: đường qua UI so `RenderGraph.renderPixels` **bit-exact** (lệch
  max abs = 0.0, reviewer tự chạy lại xác nhận); bản 16F ship thật lệch đúng 1 nấc half-float
  4.88e-4 → 74.45 dB; present ở 1:1 lệch 0.0. Kéo slider **không ghi đĩa**, chỉ ghi 1 lần khi thả
  tay/đổi ảnh. **Chọn mặt**: `EditState` trước đây không có khái niệm mặt đang chọn; chốt mô hình
  slider vẫn dùng chung cho cả ảnh, thêm đúng 1 số nguyên `perImage["selectedFace"]` (vắng = mọi
  mặt = hành vi cũ) — để trong `perImage` vì `Preset` **không có** field này (đã kiểm trực tiếp
  `RPCore/Preset.swift`, không chỉ tin báo cáo) nên "mặt số 2" không đi theo preset sang ảnh khác;
  chọn mặt **thu hẹp `RenderRequest.faces`, không sửa node** (đã grep xác nhận không node nào tham
  chiếu `FaceSelection`) → mọi số đã đo của 4 nhóm slider **không đổi**; áp cho cả 3 nhóm phụ thuộc
  mặt kể cả Da, Color không bao giờ bị thu hẹp. UI: khung chữ nhật quanh từng mặt trên canvas, chạm
  để chọn, hit-test ưu tiên khung nhỏ nhất. **4 cờ nhóm slider bật mặc định ở *app target*
  (`App/AppEngineSetup.swift`), gói RPEngine vẫn mặc định tắt** — luật "flag mặc định tắt" là luật
  của thư viện, app là chỗ số đã đo được dùng (cả 4 nhóm đã có golden 79.0/82.7/89.9/136.3 dB); tắt
  lại qua `RP_DISABLE_GROUPS`/`defaults write`, không cần build lại. **Chưa bật export** (rủi ro
  ~936 MB scratch Da+Mắt/Răng ở ADR-0011 chưa kiểm trên iPhone thật) — task này chỉ dựng đường
  `RenderQuality.preview`. Phân tích khuôn mặt chạy **1 lần/ảnh** qua seam `FaceInputProviding`
  (RPEngine không import Core ML; adapter ở app target dùng lại `FaceAnalysisRenderBridge`, cache
  key `<hash>@<w>x<h>` vì cùng ảnh 2 độ phân giải là 2 kết quả khác nhau) — có test ghim 100 lần đổi
  slider = 0 lần phân tích thêm. Tốc độ M1 Pro, ảnh a6300 thật (4000×6000) ở preview 2048 px: đủ 4
  nhóm **8.03 ms → 125 fps**, riêng lẻ color 1.64/da 3.26/mặt 0.71/mắt-răng 1.88 ms, present
  (zoom/pan) 0.39 ms, kéo slider 60 khung liên tiếp **8.25 ms/khung → 121 fps**; chi phí 1 lần/ảnh:
  decode 117.4 ms + upload 11.5 ms. iOS Simulator: 7.47 ms preview đủ 4 nhóm / 8.97 ms mỗi khung khi
  kéo; decode 464.8 ms. **Chưa đo trên iPhone thật** — giống S1/S2/S3/FaceAnalyzer/Da/Mặt/Mắt-Răng/
  Color. Giới hạn ghi rõ: `RenderGraph.render` vẫn `waitUntilCompleted` **trên main thread** (~8 ms/
  khung, thoải mái ở 60 Hz máy này, rủi ro thật trên máy chậm hơn — sửa là sửa `RenderGraph` chứ
  không phải UI, nên đợi số máy thật); khung mặt là hình chữ nhật chứ không phải viền mesh; chưa ai
  chấm render bằng mắt — item này làm các hằng số *nhìn thấy được*, không phải tinh chỉnh chúng.
  Review vòng 1 bắt 1 lỗi phải sửa (ADR-0013 trích số cũ 9.29 ms/35.7 ms không khớp file bench thật
  — đã sửa khớp lại toàn bộ số trong ADR với file JSON hiện có) — đã sửa, không cần review lại vì
  chỉ là lỗi tài liệu, không phải code. Số liệu:
  `Research/bench/p2-live-preview-{macos,ios-simulator}.json`, `Scripts/bench-live-preview.sh`,
  `docs/ADR-0013`.
- **Đã làm (2026-09-08), slider hai chiều −100…100, khoanh vùng đúng nhóm "Màu":** mở lại đúng
  một điểm ADR-0012 đã ghi là "cần quyết định ở tầng plan". **16/18** slider Color thành
  −100…100; **`curves` và `autoDodgeBurn` giữ 0…100**; **Da/Mặt/Mắt-Răng không đụng tới**, vẫn
  0…100. Lý do mở: nhóm Color là nhóm duy nhất phải **sửa cái đã có trong file** chứ không phải
  thêm hiệu ứng — ảnh a6300 (hoặc JPEG đã qua preset người khác) về tay đã quá sáng/quá rực/quá
  ấm, và với thang 0…100 thì "bớt đi" là không thể diễn đạt. Lập luận cũ "một chiều là **bắt
  buộc** vì `setSlider` xoá key ở 0" **đúng một nửa**: hợp đồng chỉ cần **mặc định == trung tính
  == identity**, không hề cấm có giá trị ở **cả hai phía** của 0. 0 vẫn là mặc định, vẫn bị xoá
  khỏi JSON, vẫn passthrough **bit-exact** (đo lại: max abs = **0**) — cái thật sự bị cấm là
  slider trung tính ở 50, và vẫn không có cái nào. **Không nới `Slider.range` toàn cục** (một
  dòng, compile được, và sai): tra cứu theo **(section, parameter)** qua
  `Slider.range(for:in:)` với `bidirectionalSections = {color}` + `oneDirectionalParameters`;
  nới toàn cục sẽ cho slider Mặt nhận −100 — giá trị `FaceReshape` không có nghĩa gì, không
  control-point MLS nào thiết kế cho nó, ADR-0010 chưa đo bao giờ — và Mịn da −100 = "thêm
  nhiễu". Có regression test hai đầu ghim chuyện này: `SliderRangeScopeTests` (RPCore),
  `SliderPanelLayoutTests` (RPUI), và `EditorModelTests` chạy model thật: −40 vào `color.exposure`
  **sống tới đĩa**, −40 vào slider Da **kẹp về 0 và bị xoá key**. Hai slider giữ một chiều là
  **có lập luận, không phải bỏ sót**: `curves` là *cường độ* một look film cố định — nghịch đảo
  của một look không phải là look, và ngoại suy qua 0 làm **kẹp thật** (toe nâng 0.030 → đen
  thành **−0.030**, bẹp 3 % đáy thang); `autoDodgeBurn` là **phép sửa lỗi** đo sai số sáng cục bộ
  của chính khung đó rồi giảm nó đi, đảo dấu = **khuếch đại đúng cái đốm nó sinh ra để xoá**.
  Nửa âm **không phải là bản soi gương** của nửa dương — soi gương sai đo được ở 4 chỗ, nên mỗi
  slider đối xứng trong **không gian mà phép toán sống**: exposure `exp2(a)` đối xứng theo
  **stop** (−100 = 0.5×, nghịch đảo đúng của 2×; gain `1+a` sẽ ra **đen thui**), WB
  `pow(1±k, a)` đối xứng theo **log gain** (điểm cuối vẫn đúng 1.22/0.78/0.88 của ADR-0012, và
  −x là nghịch đảo **từng kênh** của +x), Highlights/Shadows dùng **gamma nghịch đảo** `1/g` với
  `|a|` làm trọng số trộn (bản soi gương ngoại suy sẽ đẩy pixel gần đen **xuống dưới 0**),
  Saturation **tuyến tính** theo hệ số nhân chứ không mũ (mũ `2^a` chỉ tới 0.5× và **không bao
  giờ chạm** trắng đen). Contrast là chỗ duy nhất ngoại suy *đúng*: trộn ngược khỏi smoothstep
  làm ảnh phẳng về xám giữa, vẫn giữ hai đầu và vẫn **đơn điệu** (dốc đáy **0.750 > 0**, đo).
  **Bug thật đã bắt được, không phải dọn dẹp**: mọi test `> 0` và mọi tổng "có gì bật không" đều
  viết từ thời chỉ có số dương — `active = exposure + contrast + …` với dấu sẽ cho **exposure
  +50, contrast −50 → tổng 0 → trả về ảnh gốc** trên tấm ảnh người dùng vừa chỉnh; y hệt ở
  `hslTotal` (đổi tên `hslAbsoluteTotal`) và `needsLinearLight` (bỏ qua vòng ánh sáng tuyến tính
  khi exposure **âm**). Đã đổi hết sang `!= 0` và **tổng trị tuyệt đối** `fabs()`, có test ghim:
  cặp triệt tiêu vẫn đổi ảnh **0.1418** (exposure/contrast) và **0.3023** (HSL), không phải 0.
  `needsDodgeBurnAnalysis` **cố tình giữ `> 0`** vì đó đúng là slider không bao giờ âm. Giữ
  nguyên quy ước dấu `highlights`/`shadows` của ADR-0012 (dương = **kéo vùng sáng xuống**,
  **ngược Lightroom**): lật bây giờ sẽ **âm thầm diễn giải lại mọi giá trị đã ghi** trong
  `edits/*.json`, nên ghi vào tài liệu + dòng direction trên UI thay vì lật. Golden (M1 Pro):
  từng slider ở **−100** đạt **142.96–174.60 dB** (thấp nhất `wbTemperature`, cao nhất `hslBlue`,
  cộng `hslAqua`/`hslGreen` vô cực như cũ), composite trộn dấu **138.05 dB**, **toàn node trộn
  dấu 139.33 dB** (max abs 5.4e-7), toàn dương 136.58 dB — bar 45 dB. Số PSNR không nói được:
  Highlights −100 **đẩy đầu sáng lên +0.0360** (so −0.0483 ở +100), đầu tối **đúng 0**; Shadows
  −100 **dìm đầu tối −0.0755**, đầu sáng **0**, pixel tối nhất còn **0.00757 > 0** và **0 kênh
  bị kẹp**; Exposure −100 = **−1 EV** (tỉ lệ 0.49999995 — *số cũ, nay −5 EV / 0.031250*); Saturation −100 = trắng đen **thật**
  (chroma dư **0.0**) và 8 dải HSL cùng −100 khớp đúng nó (lệch **3.0e-8**); Contrast dải ramp
  0.6478 → **0.5596** ở −100 (và 0.7360 ở +100); WB ±60 quay về lệch **0.00201** ngoài vùng kẹp
  (0.0347 nếu tính cả 2880 kênh kẹp ở mảng màu bão hoà — ghi cả hai, không chỉ số đẹp; *claim
  round-trip này đã hết hiệu lực từ 2026-09-21, xem bên dưới*). **Tốc độ
  có trả giá và đã đo tử tế**: 3 `pow()`/pixel thay 3 phép nhân-cộng ở khối WB. Đọc lần đầu ra
  **+14 %** ở 24 MP nhưng **chạy lại 3 lần mới dám kết luận** — biên độ run-to-run của
  `all_sliders` là **~6 %**, nên +14 % là nhiễu: 9.197 ms (nền ADR-0012) → **9.538 / 9.966 /
  10.088**, tức **+8 %** theo median. Cái làm số này đọc được là **hàng control**: `all_sliders_
  at_zero` (nhánh passthrough, chỉ đổi thêm `fabs()`) đi **2.078 → 2.097 ms = +1 %**, tức máy
  **không trôi**, và +8 % kia là chi phí thật của `pow()`; `tone_only` +4.6 % đều cả 3 lần (khối
  có exposure+WB, không có HSL/D&B) khớp cùng giải thích. Preview 2048 px **1.449 ms GPU (1.72 ms
  wall) → 581 fps** (bar 30 fps; `all_sliders_fps` trong JSON tính theo wall, cùng cách ADR-0012
  trích — bảng so sánh ở trên dùng GPU median cả hai phía nên vẫn cùng hệ quy chiếu), 24 MP
  **9.54 ms** (bar 8 s), **trộn dấu tốn ngang toàn dương** (10.237 ms) — không
  có đường chậm cho giá trị âm. Bộ nhớ **không đổi** (2.46 MB). Ghi rõ một tối ưu **cố ý chưa
  làm**: 3 `pow()` đó có tham số **uniform** (`pow(1.22, wbTemperature)` giống hệt mọi pixel) nên
  hoàn toàn tính được 1 lần trên CPU rồi truyền vào — lời ~0.8 ms/khung ở 24 MP, nhưng đổi ý
  nghĩa và layout `ColorParams` (đang bị test ghim stride) và kéo theo `ColorReference`; với 3 bậc
  độ lớn dư địa so bar export thì không đáng đổi trong task này, ghi lại để là **nước đi đã biết
  chứ không phải phát hiện sau này**. iOS Simulator chạy lại cùng schema: **golden giống hệt Mac
  từng chữ số** (0 / 142.96–174.60 / 138.05 / 139.33 dB) — đúng như kỳ vọng và đáng nói: claim độ
  chính xác là tính chất của **shader**, không phải của GPU chạy nó; wall-clock 11.6 ms ở 24 MP,
  4.577 ms preview, `gpu_median_ms` ở Simulator vô nghĩa (`is_real_device: false`). UI: track vẽ
  **0 ở giữa** và fill từ tâm ra cho hàng hai chiều, số có **dấu `+` tường minh** (chỉ ở hàng hai
  chiều), dòng direction **gọi tên cả hai đầu** (`+ ấm hơn · − lạnh hơn`), VoiceOver đọc
  `"+40, từ -100 đến 100"`, phím tăng/giảm kẹp theo `range.lowerBound` chứ không phải 0 cứng —
  và `SliderParameter.range` **đọc từ `RPCore.Slider`** chứ không tự khai, nên panel không thể
  mời một giá trị mà document sẽ kẹp mất. Test: **RPCore 73 + RPEngine 166 + RPUI 103 = 342
  pass**. Giới hạn ghi rõ: **chưa ai nhìn render ở −100** — nửa âm mang đúng bộ hằng số chưa tinh
  chỉnh của nửa dương, golden chỉ chứng minh GPU tính đúng công thức đã viết chứ không chứng minh
  công thức đẹp; WB ±x **không** round-trip bit-exact (0.002, tệ hơn ở chỗ kênh bão hoà); chỉ
  nhóm Màu hai chiều. Số liệu: `Research/bench/p2-color-{macos,ios-simulator}.json`,
  `Scripts/bench-color.sh`, `docs/ADR-0016`.

**Cập nhật 2026-09-21 — "Nhiệt độ" thành CCT thật (Kelvin/mired + Bradford) và "Phơi sáng" nới ±5 EV
(`docs/ADR-0023`):** user (nhiếp ảnh gia, test ảnh a6300 thật) báo kéo "Nhiệt độ" trên ảnh ám vàng nặng
gần như không ăn thua, và đọc code thì đúng: `kRPWBTemperatureGain = 0.22` **không hề có nhiệt độ màu
trong đó** — chỉ là một gain von Kries cố định `pow(1 ± 0.22, a)` trên R/B. Đo ngược lại từ nền D65: toàn
bộ hành trình ấm của slider cũ chỉ bằng **+48 mired** (≈ declared 9462 K) và toàn bộ hành trình lạnh chỉ
**−43 mired** (≈ 5068 K), trong khi một cast tungsten 3200 K lệch **159 mired** — tức slider cũ không đi
nổi 1/4 quãng đường cần thiết, và đúng ở **chiều lạnh** như user phàn nàn. Thay bằng: giá trị slider = **nhiệt
độ ánh sáng user khai báo** (đúng định nghĩa slider Temp của Lightroom), nội suy **tuyến tính theo mired**
giữa neutral của chính bức ảnh và 2000 K (−100) / 50000 K (+100), rồi dựng **Bradford chromatic adaptation**
từ illuminant khai báo về neutral. Hằng số đều là **số công bố được trích dẫn**: quỹ tích Planck theo Kim et
al. (2002), `M_A`/`M_A⁻¹` và ma trận sRGB/D65 theo Bruce Lindbloom. Ma trận (không phải diagonal) vì Bradford
chỉ chéo trong **không gian cone** — ép về chéo trong primaries sRGB thì đòi gain xanh lam **48.7×** thay vì
6.45×. Tính **1 lần/khung trên CPU** (`WhiteBalance.linearRGBGain`) rồi truyền `float3x3` vào kernel, tức **bỏ
3 `pow()`/pixel** — đúng nước đi ADR-0016 đã ghi là "biết nhưng cố ý chưa làm". `wbTint` **không đụng tới**.
Số đo: cast 3200 K trên xám tuyến tính 0.4 — lệch kênh **0.5281** trước; công thức **cũ** ở đầu −100 chỉ gỡ
được 28 % (**0.3820**); công thức mới ở **−45.9** còn **0.00050**. Qua **RenderGraph thật** (khung 64×64, một
slider trong `EditState` thật): spread **1.402 → 0.0341** ở slider −45, **còn dư địa** (không phải kịch
slider), và hàng **control** slider 0 trả lại ảnh **đúng từng bit** (max abs = 0). Ở nửa hành trình, hệ số R/B
tuyến tính: **1.8341× / 0.1209×** so với **1.2506× / 0.7996×** của gain cũ → chiều lạnh mạnh hơn **6.6×**.
`kRPExposureStops` 1.0 → **5.0** (chuẩn Lightroom; lý lẽ cũ "quá 1 stop thì chụp lại hoặc redevelop RAW" sai,
vì app **không có** RAW redevelop — spike S4 chưa làm): +100 = **32.000004×**, −100 = **0.031250×**, và đã quét
toàn ảnh xác nhận không NaN/không âm ở hai đầu. Golden **không đổi**: all-sliders-0 vẫn **max abs 0 bit-exact**
(matrix được **short-circuit** về identity ở amount 0 vì `M_A⁻¹·M_A` chỉ về identity tới 4.4e-7), mọi tầng
PSNR vẫn ≥ 45 dB; `ColorParams` stride 96 → **144 B**. **EXIF thì sao**: dump `CGImageSourceCopyPropertiesAtIndex`
+ `CGImageMetadata` cho ARW và JPEG a6300 thật → **không có Kelvin ở đâu cả**, `Exif/WhiteBalance = 0` chỉ là cờ
auto/manual, **không có dictionary maker-note nào**. `CIRAWFilter.neutralTemperature` *có* (6816 K cho
DSC05123, dải 6072–7383 K qua 5 file) nhưng **cố ý chưa nối vào**: nó thuộc đường RAW (spike **S4**), tốn
**~40 ms ấm / ~190–230 ms lạnh mỗi file ARW**, và chênh so với D65 nhiều nhất **19 mired** — không nhìn thấy
được. Đã dựng sẵn seam `RenderRequest.referenceColorTemperatureKelvin: Double?` (nil ⇒ 6500 K) có test, chưa
ai điền. Lý do "thang tương đối" là **đúng** chứ không phải hạn chế: `ImageDecoder` hôm nay decode mọi file
(kể cả ARW) bằng `CGImageSourceCreateThumbnailAtIndex` → **JPEG preview nhúng trong máy ảnh**, không có
calibration sensor nào để neo Kelvin tuyệt đối — đúng tình huống mà **chính Lightroom** cũng chuyển sang thang
−100…+100 cho JPEG/TIFF. Giới hạn ghi rõ: dưới khoảng −70 kênh đỏ của pixel trung tính **kẹp về 0** (gain trắng
ở −100 là (−0.373, 0.858, 6.451) — gamut sRGB, Lightroom ở Temp 2000 cũng vậy); **±x không còn round-trip** (cố
ý); neutral vẫn là 6500 K cho mọi ảnh; **vẫn chưa ai nhìn render**.

**Cập nhật 2026-09-21 — bấm vào số để gõ giá trị, double-click thanh trượt để reset về 0** (cùng ngày, sau đợt
Kelvin ở trên, `RPSliderRow`/`RPSliderTrack` dùng chung cho **mọi** slider trong app): số hiển thị giờ bấm được,
gõ số rồi Enter/mất focus để commit, qua đúng 1 clamp + làm tròn `RPSliderTrack.value(atFraction:)` đã dùng cho
kéo (không có giá trị nào field gõ ra mà kéo không tạo được); input không phải số thì revert, không ghi đĩa.
Riêng "Nhiệt độ" nhận **Kelvin thật** (gõ "3200" → viết amount −46, đúng hàm nghịch đảo mới
`WhiteBalance.amount(declaringKelvin:neutralKelvin:)`, sai số tối đa 3.3e-16 qua 201 bước × 3 neutral) — gõ số
thô −100…100 sẽ trả lại đúng cái vô nghĩa mà đợt hiện Kelvin ở trên vừa sửa. Double-click **không** thêm gesture
recogniser mới (tránh phá tranh chấp cuộn-vs-kéo vốn đã mong manh trên iOS) — nhận diện "cú click thứ 2" hậu kỳ
từ chính `onEnded` hai gesture cũ đang có (≤0.35s, ≤16pt, một cú kéo thật luôn xoá trạng thái chờ). **Bắt được 1
bug thật khi viết test**: commit hiện-Kelvin trước đó (đợt trên) quên chia /100 nên **mọi** giá trị khác 0 hiện
sai (kẹp luôn về 2000K/50000K); render thì luôn đúng (node đã chia /100 sẵn), chỉ nhãn hiển thị sai — đã sửa +
có test chốt lại. Còn treo, chưa ai xác nhận: bàn phím số trên iPhone có thể che khay slider ~250pt (không có
code né bàn phím) — cần xem trên máy thật.

**Cập nhật 2026-09-21 — biểu đồ màu histogram, nổi góc trên-phải canvas, chỉ trên macOS** (yêu cầu mới của
user, không nằm trong phạm vi Phase 6 gốc; `docs/ADR-0024`): đếm 256 bin R/G/B (+ luma) trên **ảnh đã render
xong** (giá trị sRGB đã encode, đúng cái mắt nhìn thấy, không phải linear light), bằng atomic trong Metal —
mỗi threadgroup 16×16 gom vào 1024 counter threadgroup-memory trước khi merge 1 lần vào buffer chính, đọc lại
qua `.storageModeShared` + `addCompletedHandler`, **không có `waitUntilCompleted` nào trên đường tương tác**.
Không debounce theo thời gian: 1 lần đọc chạy tại 1 thời điểm, có ảnh mới trong lúc đọc thì đánh dấu để đọc lại
đúng 1 lần sau — tự nương theo tốc độ GPU thay vì đoán số ms. Đo trên M1 Pro: chi phí biên **+0.599 ms/lần vẽ
lại** (tổng 1.548 ms = **646 fps**, so với ngưỡng 30 fps của kế hoạch), so với đường đọc stall cũ
(`readOutputPixels`, chỉ dùng cho test) là **7423×** chậm hơn nếu dùng nhầm. Không thêm `RPEngineFeatureFlags`
— lý do: đây là 1 lượt đọc ảnh đã xong, không đụng `RenderRequest`/pixel path nào, nên không rơi vào đúng 2 lý
do các cờ khác trong Phase 6 tồn tại (thuật toán chưa đo trên iPhone thật, hoặc kernel dùng chung nhiều nhóm);
`showsHistogram: true` ở 1 điểm gọi (`MacEditorView`) đã là công tắc tắt-mở tương đương. Bắt được 2 bug thật lúc
viết test: (1) kernel Metal ban đầu **không compile được** (sai kiểu thuộc tính `[[threads_per_threadgroup]]`),
khiến `MetalContext.shared` về `nil` và cả 10 test **tự pass rỗng** vì guard `else { return }` — sửa bằng 1 hàm
`requireContext()` mới ném lỗi thay vì bỏ qua lặng lẽ; (2) đường đọc đồng bộ (test/bench) từng dùng chung ring
buffer với đường đọc bất đồng bộ (tương tác), có thể đọc trúng buffer đang bị ghi dở — tách hẳn 1 buffer thứ 4
riêng cho đường đồng bộ. Đã review độc lập, xác nhận cả 2 bug trên là thật và đã sửa đúng, chạy cả macOS lẫn
iOS Simulator xanh (tính năng chỉ bật trên macOS, iOS chỉ cần không bị ảnh hưởng). **Còn treo, chưa ai nhìn**:
chưa có ai chụp màn hình xem 3 kênh màu chồng lên nhau có đọc được không ở kích thước 164×88pt đã ship.
- `RenderGraph` slider (Màu −100…100 cho 16/18 key, các nhóm còn lại 0–100 — `docs/ADR-0016`):
  - **Da**: Mịn da, Giữ texture, Đều màu da, Khử đỏ, Khử bóng dầu, Sáng da, Quầng thâm, Nếp nhăn.
  - **Mặt**: Bóp mặt, Gò má, Hàm, Cằm, Trán, Thái dương, Mũi (thu nhỏ/sống/đầu), Mắt (to/khoảng cách/nghiêng), Miệng (to/cười), Môi đầy.
  - **Mắt/Răng**: Sáng mắt, Trắng lòng trắng, Nét mắt, Trắng răng.
  - **Color**: Exposure, Contrast, Highlights, Shadows, WB (temperature + tint), Vibrance, Saturation, Curves, HSL (8 dải màu), Auto D&B — **18 key**.
- Golden tests PSNR ≥ 45 dB; bench trên iPhone ghi file.

**Cập nhật design (2026-09-10), Turn 3 canvas — "Bộ công cụ đầy đủ theo ảnh tham chiếu":** design canvas
(`claude.ai/design/p/60d411fe-...`) thêm 6 màn hình mới (3a-3f) đưa ra một **rail 19 mục** (thay rail 6 nhóm
hiện tại) theo một app retouch tham chiếu (kiểu Meitu/Facetune), cùng vài chrome mới: khoá nền (background
lock), chế độ Tự động/Thủ công + cọ mask thủ công, thư viện Mẫu (template), bảng Looks/AI Retouch. Quyết định
của user: **làm UI/rail trước, các tính năng lớn/tốn effort thì deactivate (hiện dạng khoá/dimmed, không xây
thuật toán mới đợt này), rồi cập nhật plan** — chi tiết mapping ở `docs/design/SPEC.md` §"Turn 3". Việc cần
làm ngay (Phase 2, UI-only, không thêm RenderGraph node): rail 19 icon (iPhone ngang dưới, macOS dọc phải),
nối 5 mục có sẵn engine thật (Mặt, Mắt, Bọng mắt, Răng → panel Mắt&Răng hiện tại, Mịn da + Kiềm dầu → panel
Da hiện tại) vào các panel **hiện có** (không xây lại UI grid+subtab+single-slider của mockup — pattern đó
tự nó cũng bị khoá, xem SPEC), 12 mục còn lại (Mẫu, Tự động, Thu gọn, Cơ thể, Sửa da, Săn chắc, Căng mọng,
Mụn, Đầu, Tạo khối, Xoá vật thể — Trang điểm/Tóc đã khoá sẵn) hiện dimmed/inert giống Trang điểm/Tóc. Khoá
nền, Tự động/Thủ công, cọ mask, Mẫu, Looks: render nhưng không có tác dụng lên `RenderGraph`/`EditState`.
Việc lớn bị dời (không phải bỏ, ghi nhận lại theo đúng chỗ đã có trong plan):
- **Mụn (acne removal)** → đã có trong Phase 5 ("xoá mụn auto + brush heal/clone"), không phải việc mới.
- **Tóc, Trang điểm** → Phase 5 (đã có).
- **Cơ thể (body reshape)** → Phase 6 ("body reshape", đã có).
- **Xoá vật thể (object removal, LaMa inpaint)** → gần với Phase 6 "tóc con bay (LaMa)", mở rộng phạm vi LaMa
  sang xoá vật thể tự do — ghi thêm vào Phase 6 khi tới lượt, chưa ước lượng riêng.
- **Mới, chưa có trong plan trước đây — thêm vào Phase 6 "Nâng cao"**: Đầu (head reshape, khác face warp vì
  đổi cả khung đầu/tóc), Tạo khối (contour — tô sáng/tối theo landmark, gần với "Auto D&B" của nhóm Màu nhưng
  khoanh vùng theo mesh chứ không toàn khung), Thu gọn/Săn chắc/Căng mọng (slim/firm/plump — nhánh của body
  reshape, cần body pose/segmentation trước, xem §1.2 "Body pose: để sau"), Sửa da (skin-fix, tên mơ hồ trong
  mockup — cần hỏi lại ý nghĩa cụ thể khi tới lượt làm, không suy đoán), Tự động (one-tap auto retouch — áp
  một preset/công thức cố định của toàn bộ nhóm, cần chốt công thức trước khi làm chứ không phải render mới).
- **Mẫu (template gallery) / Looks (AI Retouch preset picker)**: về bản chất là mở rộng của hệ **Preset** đã
  có trong Phase 3 (lưu/áp EditState) — khi làm Phase 3 preset UI, cân nhắc dùng lại chính UI Mẫu/Looks này
  thay vì xây preset UI riêng, nhưng đó là quyết định của lúc làm Phase 3, không phải bây giờ.
- **Khoá nền (background lock)**: cần segmentation chủ thể để gate node theo mask nền/foreground — chưa có
  hạng mục riêng trong plan, thêm vào Phase 6 cùng "background clean" (đã ghi ở đó, background lock là tiền
  đề nhẹ hơn của background clean — làm lock trước blur/clean sẽ tự nhiên hơn).
- **Chế độ Thủ công + cọ mask (manual paint mask)**: hạ tầng dùng chung cho nhiều tool ở trên (brush add/
  subtract một mask cục bộ rồi mới áp slider) — thêm vào Phase 6, làm trước khi làm bất kỳ tool "Thủ công" cụ
  thể nào ở trên vì chúng đều cần nó.

**Cập nhật (2026-09-18) — rail 19 mục phẳng ở trên đã bị thay bằng rail 2 tầng "bộ phận → tính năng con".**
Đoạn 2026-09-10 ngay trên giữ nguyên làm lịch sử; phần *cấu trúc* của nó không còn đúng. Ba vòng phản hồi của
user, cùng một lỗi: (1) "Răng" mở panel mắt; (2) "Mắt" và "Bọng mắt" là hai cửa vào **cùng một** nội dung,
không có gì phân biệt — user bác luôn lập luận "hai mục cùng sáng là đúng"; (3) "Mịn da" và "Kiềm dầu" dùng
chung icon `sparkles` và mở chung một panel không lọc. Quyết định của user (đã hỏi lại và chốt): **tái cấu
trúc rail thành 2 tầng** thay vì vá từng cặp. Kết quả đã ship, UI-only, **không thêm RenderGraph node,
không thêm `EditState.SectionKey`, không migrate gì trên đĩa**:
- Top level còn **8 mục cuộn + chip "Màu" ghim**, **3 nhóm cha**: **Mặt** *(cha)* · **Da** *(cha)* · Mẫu ·
  Tự động · Trang điểm · **Cơ thể** *(cha)* · Tóc · Khoá nền.
- Con của **Mặt**: Hình dáng mặt · Mắt · Răng · Đầu · Tạo khối · Căng mọng · Mụn.
  Con của **Da**: Mịn da · Kiềm dầu · Sửa da. Con của **Cơ thể**: Thu gọn · Săn chắc.
- **"Da" là nhóm cha riêng, không nằm trong "Mặt"** (user chỉnh lại ngay trong ngày): mịn da là khái niệm
  **toàn thân**, engine hôm nay mới chỉ áp qua mask mặt và chính "Sửa da" (`bodySkinSync`) là cái
  mở rộng nó ra cổ/tay/ngực — nên "Sửa da" là **con của "Da"** chứ không đứng lẻ ở top level.
  *(2026-09-21: "Sửa da" hết khoá, mở panel 1 toggle của riêng nó — xem "Trạng thái 6.2 — Sửa da".)*
- **"Bọng mắt" bị xoá hẳn** (không phải trỏ lại), "Mặt" cũ (15 slider warp) thành con **"Hình dáng mặt"**.
- Hai namespace tách panel: `eyesTeeth` → "Mắt" (3) / "Răng" (1), `skin` → "Mịn da" (7) / "Kiềm dầu" (1) —
  qua `SliderSectionDescriptor.storageKey`, engine `SkinSliders`/`EyesTeethSliders` và node giữ nguyên.
- Chạm mục cha = mở **con chưa khoá đầu tiên** + hiện dải tab con trong panel (`RailChildStrip`); mục cha khoá
  khi **mọi** con đều khoá (hiện là "Cơ thể"). Chi tiết ở `docs/design/SPEC.md` §Turn 3 "Rail hierarchy".
- Trạng thái khoá của từng tool **không đổi** trong đợt này: Tạo khối vẫn khoá (node có nhưng
  `RPEngineFeatureFlags.contourSliders` mặc định tắt), Đầu/Căng mọng/Mụn/Thu gọn/Săn chắc/Sửa da/Tự động/
  Khoá nền vẫn khoá.
  *(Cập nhật 2026-09-21: **Tạo khối đã được nối UI** và không còn khoá — nó mở panel riêng 3 slider, cờ engine
  vẫn tắt nên nhóm bị disable kèm lý do thay vì khoá cả rail item. Xem "Trạng thái 6.2 — Tạo khối" ở §Phase 6.
  Cùng ngày, **"Sửa da" cũng đã được nối UI** theo đúng cách đó — panel riêng chỉ có **1 toggle**, cờ
  `bodySkinSync` vẫn tắt; xem "Trạng thái 6.2 — Sửa da" ở §Phase 6. Và **"Đầu" cũng vậy** — panel riêng 3
  slider, cờ `headSliders` vẫn tắt, kèm detection notice "Không phát hiện được viền tóc."; xem "Trạng thái
  6.2 — Đầu" ở §Phase 6. **Đầu là mục cuối của hàng đợi UI Phase 6.2**: cả ba nhóm có engine mà chưa có panel
  (Tạo khối · Sửa da · Đầu) nay đều mở được panel, nên không còn "engine xong nhưng UI không tới được" trong
  6.2. Sáu mục còn lại trong danh sách trên — Căng mọng, Mụn, Thu gọn, Săn chắc, Tự động, Khoá nền — vẫn khoá,
  và **khoá vì lý do khác**: năm mục đầu chưa có engine, riêng Khoá nền có engine nhưng đang chờ số đo trên
  iPhone thật (ADR-0018).)*

**Cập nhật kế hoạch (2026-09-11), Phase 6 chi tiết + Share Extension:** Input: `docs/HANDOFF-remaining-features-2026-09-10.md` (13 mục rail khoá + yêu cầu Share Extension), 3 research pass
song song (mask/segmentation, body/head/contour, object-removal+preset+Share Extension — không phải spike đo số,
chỉ khảo sát API/kỹ thuật khả thi để lên kế hoạch, giống cách §1 ban đầu được viết trước Phase 0). Kết quả: Phase 3
có thêm một phase con (3B, Share Extension) chạy song song vì không đụng RenderGraph/Vision; Phase 3 tự nó có thêm
việc nhỏ (mở rộng Preset thành thư viện Mẫu/Looks); Phase 6 được viết lại có **thứ tự phụ thuộc rõ** thay vì một
danh sách phẳng, cộng một spike mới (S5, giống mẫu spike go/no-go của Phase 4) cho nhóm body reshape. Chi tiết đầy
đủ từng mục ở §"Phase 6" bên dưới; đây là tóm tắt các quyết định/thay đổi so với `docs/PLAN.md` bản trước:

- **Xác nhận giữ nguyên**: Mụn (Phase 5, DoG+PatchMatch/LaMa nhỏ), Trang điểm/Tóc (Phase 5) — không có gì mới cần
  nghiên cứu thêm, đúng như HANDOFF §2.2 mục 3/6 đã ghi. Mụn có thêm một ghi chú lịch: nếu Cọ mask (Phase 6.1) đã
  xong trước khi Phase 5 bắt đầu thì "brush heal/clone" của Mụn nên tái dùng thẳng, không dựng brush riêng.
- **Mẫu (templates)/Looks chuyển hẳn vào Phase 3** (không phải Phase 6) — về bản chất là UI cho `RPCore.Preset` đã
  có sẵn CRUD theo-project trong `ProjectStore` (`presets/` bundle). Việc thêm: kho preset **dựng sẵn** (bundle
  resource, "Cho bạn"), kho preset **toàn cục ngoài project** cho "Của tôi" (project chưa có, chỉ có theo-từng-
  project — thêm một store nhỏ tái dùng nguyên `Preset`/`AtomicFileWriter`, rỗi Application Support/app container),
  và favorites (`Set<PresetID>` hoặc field bool). Hai việc này rẻ, không phải thuật toán mới.
- **Share Extension là Phase 3B mới**, chạy song song Phase 3 (không đụng file chung), chi tiết dưới.
- **Phase 6 viết lại theo tầng phụ thuộc** (6.0 spike → 6.1 hạ tầng dùng chung → 6.2 việc rẻ độc lập → 6.3 phụ
  thuộc 6.1 → 6.4 phụ thuộc spike 6.0 → 6.5 Tự động, phụ thuộc Phase 3 xong).
- **2 câu hỏi cần user chốt trước khi giao việc cho coder** (không tự đoán, xem "Cần quyết định" cuối §Phase 6):
  Tự động (công thức one-tap), Looks "Cho bạn" (personalization thật hay danh sách tĩnh).
- **1 câu hỏi cũ đã tự giải quyết được, không cần hỏi lại**: tên project tự tạo khi vào từ Share Extension
  (HANDOFF §4.1 mục 3) — dự án đã có sẵn `ProjectLibrary.suggestedProjectName()` (`Packages/RPUI/Sources/RPUI/
  Model/ProjectLibrary.swift:149`, format `"Shoot yyyy-MM-dd"`, dùng khi tạo project rỗng từ UI hiện tại) — dùng
  lại đúng hàm đó cho nhất quán, không phát minh format mới.

**Cập nhật lần 2 (2026-09-11, cùng ngày):** user quyết định **loại bỏ hẳn "Xoá vật thể" khỏi phạm vi** (không
phải khoá — cắt hẳn) và **chốt luôn nghĩa của "Sửa da"**, giải quyết 1 trong 3 câu hỏi treo ở trên. Chi tiết ở
đúng vị trí của từng mục trong §Phase 6 bên dưới (đã sửa trực tiếp, không viết đè bằng block riêng); code cũng
đã sửa theo (`RailLayout.swift`/`RailLayoutTests.swift`/`docs/design/SPEC.md` — rail còn **18 mục**, 12 khoá,
không còn "Xoá vật thể"; `Packages/RPUI` 114 test xanh). Tóm tắt lý do:
- **Xoá vật thể — cắt:** lý do user đưa ra — pipeline nhận diện của dự án (Vision → BlazeFace → mesh 478 điểm →
  BiSeNet parsing) là **nhận diện khuôn mặt**, không giúp được gì cho việc chọn/xoá một vật thể bất kỳ trong
  khung hình. Đúng: research đã xác nhận việc này cần dựng cả 1 hạ tầng riêng (cọ chọn vùng tự do + LaMa
  crop/resize/blend) không tái dùng được gì từ face pipeline hiện có — khác hẳn Mụn (Phase 5), vốn vẫn dùng LaMa
  nhưng cho **vùng mụn được detect tự động trong mask da đã biết**, không phải chọn tự do. Mụn không bị ảnh
  hưởng bởi quyết định này.
- **Sửa da — chốt nghĩa:** không phải tool sửa đốm cục bộ, mà là **đồng bộ hiệu ứng da từ mặt ra toàn thân**. Lý
  do user đưa ra: các slider Da hiện có (Mịn da, Đều màu da…) chỉ tác động trong mask khuôn mặt (từ BiSeNet, chỉ
  chạy trên crop quanh mặt) — với ảnh chân dung kiểu beauty, da mặt được làm mịn/đều màu trong khi da cổ/vai/tay
  lộ ra trong khung vẫn giữ nguyên, tạo ra sự lệch chi tiết nhìn giả. Kỹ thuật cụ thể ở bảng 6.2 bên dưới.

**Cập nhật lần 3 (2026-09-11, cùng ngày):** cả 2 câu hỏi còn treo (Tự động, Looks "Cho bạn") đã được chốt qua
trao đổi trực tiếp, cộng 1 ý mới của user mở rộng "Tự động" thành 2 giai đoạn. Không còn câu hỏi mở nào chặn
việc giao task cho coder — mục "Cần quyết định" ở cuối §Phase 6 giữ lại làm log quyết định, không còn mục nào
đang chờ. Tóm tắt:
- **Tự động v1 — chốt công thức**: không đụng nhóm Mặt (đúng đề xuất — rủi ro warp sai tỉ lệ), chỉ Da + Color
  (+ Mắt nhẹ), dùng nguyên công thức khởi đầu đã đề xuất (Mịn da 30, Đều màu da 20, Sáng mắt 15, Auto D&B 40)
  làm mặc định v1. Có thêm **1 slider cường độ tổng** sau khi áp — kéo giảm/tăng toàn bộ combo thay vì phải vào
  từng slider riêng. Chi tiết ở 6.5.
- **Looks/Mẫu "Cho bạn" — chốt: danh sách tĩnh cho v1, đổi tên tab** thành "Nổi bật" (tên trung tính khác cũng
  được, miễn không hứa hẹn cá nhân hoá mà v1 không làm) — áp dụng cho cả 2 màn Mẫu và Looks.
- **Ý mới của user — "Tự động v2": cá nhân hoá theo khuôn mặt đã nhận diện.** Thay vì cá nhân hoá kiểu gu-chung
  (nearest-neighbor theo lịch sử preset, phương án (b) cũ đã bỏ), user đề xuất cụ thể hơn và hay hơn: nếu khuôn
  mặt trong ảnh đang sửa **trùng với một khuôn mặt đã từng được chỉnh trước đó** (nhận diện qua nhiều ảnh khác
  nhau, không chỉ trong 1 project), thì khi bấm "Tự động" có thể áp **trung bình các thông số đã dùng cho đúng
  khuôn mặt đó**, lưu local. Đây là tính năng mới, nặng hơn nhiều so với những gì đã research — cần model
  **face embedding/re-identification** hoàn toàn mới (pipeline hiện có chỉ detect + landmark + parsing, không
  nhận diện danh tính), viết thành spike riêng (**S6**) trước khi cam kết effort, tách thành mục **6.6** chạy
  sau "Tự động v1" chứ không chặn v1. Chính sách đã chốt: khi nhận diện khớp, **gợi ý cho user xác nhận, không
  tự áp im lặng** — an toàn hơn vì model nhận nhầm người là rủi ro thật (áp sai thông số cho người lạ), đặc biệt
  khi chưa có đủ số liệu tin cậy từ sử dụng thật. Chi tiết kỹ thuật ở 6.6.

### Phase 3 — Preset, Batch, Export (2 tuần + ~3-4 ngày cho Mẫu/Looks)
- Preset theo nhóm (Da/Mặt/Color…), thư viện, áp cho ảnh chọn / cả project, **auto-apply mọi ảnh mới vào project** (kể cả từ FolderWatcher/MTP).
  **Gỡ 2026-09-28**: auto-apply (nút "Tự động" trong thư viện Preset) bị bỏ theo yêu cầu user, cùng lúc với rail "Tự động" (§6.5). `Project.autoApplyPresetID` không còn; project cũ có key này vẫn mở được, key bị bỏ khi đọc.
- `BatchQueue` export nền, giới hạn theo GPU memory, thermal-aware trên iPhone.
- Export JPEG/HEIF/TIFF 8/16‑bit, profile, resize, sharpen sau resize, naming template, về Files/Photos/Share.
- **Bàn giao workflow đầy đủ (chưa tether)**: chụp → cắm máy/thẻ → ảnh vào project → tấm đầu chỉnh → lock preset → các tấm sau tự áp → export hàng loạt.
- **Mới (2026-09-11): dùng lại UI rail "Mẫu" đã khoá (`RailLayout`, id `templates`) làm màn preset thay vì xây UI
  preset riêng** — đúng gợi ý cũ ở HANDOFF §2.2 mục 1. Ba việc thêm, đều là CRUD/plumbing không phải thuật toán:
  (a) kho preset dựng sẵn (tab **"Nổi bật"** — đổi tên từ "Cho bạn" của mockup, chốt 2026-09-11, xem "Cập nhật
  lần 3" ở trên: danh sách tĩnh cho v1, không hứa hẹn cá nhân hoá bằng tên tab): `Preset` JSON đóng gói sẵn
  trong app bundle, decode read-only lúc khởi động; (b) kho preset toàn cục ngoài project ("Của tôi"): store
  mới nhỏ, tái dùng nguyên `Preset`/`AtomicFileWriter` của `ProjectStore` nhưng gốc ở Application Support
  (macOS) / app container (iOS) thay vì trong một `.rpproj`, vì preset "của tôi" phải dùng được xuyên project
  trong khi `ProjectStore.savePreset` hiện chỉ ghi vào đúng 1 project; (c) "Yêu thích": `Set<PresetID>` cờ
  riêng hoặc field bool trên `Preset`.
  "Looks/AI Retouch picker" (5 preset màu Gốc/Tự nhiên/Normcore/Sữa/Điện ảnh) dùng chung đúng cơ chế (a), chỉ khác
  tab hiển thị (cùng đổi tên "Cho bạn" → "Nổi bật") và giới hạn `sections` còn mỗi `color` khi tạo bằng
  `Preset.init(from:limitedTo:)` (hàm đã có). Cá nhân hoá thật cho tab này — không làm ở v1, xem "Tự động v2"
  (§Phase 6.6) cho hướng cá nhân hoá thật sự user muốn (theo khuôn mặt nhận diện, không phải theo gu-chung).

**Cập nhật (2026-09-21) — "áp cho ảnh chọn" nay là thật: multi-select + sao chép/dán thiết lập kiểu Lightroom.**
Gạch đầu dòng "áp cho ảnh chọn / cả project" ở trên trước nay chỉ có nửa sau (`PresetApplyScope.allShots`), vì
filmstrip chưa hề có khái niệm chọn nhiều ảnh. User (thợ chụp) yêu cầu đúng workflow Lightroom: chỉnh 1 tấm →
chuột phải → copy metadata chỉnh sửa → dán cho loạt ảnh đã chọn sẵn. Đã ship, UI-only + 1 kiểu giá trị mới
trong RPUI (không đổi format đĩa, không thêm node render):
- `FilmstripSelection` có thêm `selectedShotIDs` (batch) bên cạnh `activeShotID` (ảnh đang mở). Bất biến: ảnh
  đang mở **luôn** nằm trong batch, nên mọi call site cũ chỉ biết `activeShotID` không phải sửa gì.
- macOS: ⌘-click bật/tắt 1 ảnh, ⇧-click lấy dải từ anchor — đúng quy ước Finder/Lightroom. Không làm
  marquee/rubber-band: filmstrip là `ScrollView` 1 hàng, kéo ngang đã là cử chỉ cuộn.
- iOS: `PhoneLibraryView` (iPhone không có filmstrip) thêm nút "Chọn" kiểu app Photos — vào mode thì chạm để
  bật/tắt, kèm thanh hành động dưới lưới.
- Clipboard là **trong bộ nhớ**, không đụng `presets/<id>.json`: `CopiedSettings` gói đúng một `Preset`
  (`Preset.init(from:)` đã bỏ `perImage`, nên không mang theo face index/crop). Dán = `applying(_:mode:.replace)`
  + `saveEditState` cho từng ảnh — cùng đường ghi với áp preset, nên dán preset rỗng = reset đúng như "Gốc".
- Sao chép **cả cụm** (full copy), chưa có bảng tick chọn nhóm như dialog "Copy Settings" của Lightroom.
  Machinery đã sẵn (`Preset.init(from:limitedTo:)` + `applying(_:replacingSections:)`), chỉ còn thiếu UI ⇒ ghi
  lại làm **follow-up**, không nửa vời.

**Cập nhật (2026-09-22) — nhập preset Lightroom `.xmp`, màn preset thành side panel, thêm undo/redo/reset**
(yêu cầu mới của user, không nằm trong phạm vi Phase 3 gốc; nhiều đợt sửa trong 1 ngày, log gộp trạng thái
cuối, không phải nhật ký từng đợt):
- **Đọc `.xmp`**: `LightroomXMPImport.swift` (RPEngine) parse `rdf:Description` (dạng attribute lẫn dạng
  element con, tuỳ tool xuất) và ánh xạ đúng phần `crs:` RetouchPro có slider tương ứng (Exposure/Contrast/
  Highlights/Shadows/WB/Vibrance/Saturation/8 dải HSL saturation) lên `ColorSliders`; `wbTemperature` đi qua
  đúng `WhiteBalance.amount(declaringKelvin:neutralKelvin:)` (không quy đổi tuyến tính). Phần Lightroom có mà
  RetouchPro không có slider tương ứng (Texture/Clarity/Dehaze/Whites/Blacks/tone curve điểm/Look/Color
  Grading/Split Toning…) **cố tình không đọc**, không xấp xỉ lên chỗ nó không có nghĩa. **Bắt 1 bug thật khi
  test với preset thật của user** (`Research/presets/Anime - Hiep Hoang.xmp`): file đọc đúng khi test rời,
  nhưng qua `.fileImporter` trong app báo "không phải .xmp hợp lệ" — hoá ra là thiếu
  `startAccessingSecurityScopedResource()`, không phải lỗi định dạng; thông báo lỗi cũ che mất nguyên nhân
  thật, đã tách 3 nhánh lỗi (invalidXML / noDevelopSettings / lỗi quyền) để không lặp lại.
- **Nhập 1 file / nhiều file / cả thư mục**: nhiều file rời mỗi file thành 1 preset độc lập trong "Của tôi";
  nhập cả thư mục gom chung 1 group đặt tên theo thư mục (`Preset.collection`, field mới, tách khỏi `group` —
  `group` vẫn quyết định phạm vi áp dụng Mẫu/Looks, `collection` chỉ là nhãn hiển thị, tránh 1 thư mục tên
  trùng "Mẫu" đổi luôn phạm vi áp). Nhập xong vào thẳng "Của tôi" ở cường độ 100%, không hỏi tên/cường độ, không
  đụng ảnh đang mở — áp dụng là việc riêng, làm ở màn preset.
- **Màn preset đổi hẳn 3 lần trong ngày theo phản hồi user, chốt bản cuối**: (1) ban đầu là dialog nổi che
  canvas — đổi thành **side panel** cùng chỗ mọi panel slider khác (`SliderPanelView`/tool sheet điện thoại),
  vì dialog che mất canvas nên hover-preview vô nghĩa; (2) bỏ hẳn 2 tab "Mẫu"/"Looks" + hàng "Áp cho" + nút "Áp
  dụng" — chọn 1 dòng preset là xem thử ngay trên ảnh thật (`EditorModel.selectPresetForApply`), 1 thanh trượt
  **Cường độ** kéo-thả để chỉnh mạnh/nhẹ rồi ghi đĩa, đúng luật "kéo xem thử, thả tay ghi" mọi slider khác đã
  theo; phạm vi áp dụng suy ra từ `Preset.group` của từng preset (`inferredKind`) chứ không còn theo tab đang
  mở — "Gốc" (preset rỗng, `sections: {}`) vẫn trả màu về gốc đúng nhờ vậy. (3) Danh sách preset gom nhóm có
  thể **collapse/expand** ("Hệ thống" + "Của tôi" + 1 group/thư mục đã nhập) thay vì tab phải bấm qua lại; mỗi
  dòng preset chỉ còn tên (không còn tóm tắt nhóm slider/nhãn "Dựng sẵn"/ngôi sao trên từng dòng — dời ngôi sao
  xuống thanh dưới, chỉ hiện khi đã chọn 1 preset).
- **Undo/redo/reset thật**: `EditorModel.commitEditState()` giờ là điểm undo — mỗi lần ghi đĩa thật (kéo thanh
  trượt thả tay, áp preset, dán thiết lập, "Đặt lại"…) đẩy 1 mục vào `undoStack`, sửa mới xoá `redoStack`. Có
  sửa 1 race thật: nhiều lệnh ghi bắn song song qua `Task { }` không await (`resetAllSliders`/`setToggle`…) có
  thể cùng đọc `lastSavedEditState` cũ và đẩy trùng 1 mục undo — sửa bằng cách gán `lastSavedEditState` **trước**
  khi await ghi đĩa thay vì sau. Lịch sử **trong bộ nhớ theo từng ảnh**, đổi ảnh là reset (đúng yêu cầu "undo
  cho tới khi ảnh vừa được import vào"). *(Đã thay 2026-09-23, ADR-0025: lịch sử giờ **lưu vào project theo từng
  ảnh** — `history/<shot id>.json` — đổi ảnh/mở lại project vẫn undo lùi tiếp được; không còn reset khi đổi ảnh.)* Nút "Hoàn tác"/"Làm lại"/"Đặt lại" thêm vào toolbar Mac, có chữ kèm
  icon; bỏ hẳn case `.undo` cũ trong `EditorChrome.MacTool` (từng là 1 "tool" chọn được như bàn tay/cọ nhưng
  không làm gì — sai hình dạng cho 1 hành động tức thời).
- **Rail bên phải (Mac) thêm chữ dưới icon** (`GroupIconRail`, theo đúng hình `GroupTabRow` điện thoại đã có),
  và đổi tên mục rail "Mẫu" → "Preset" — lý do cả hai: user không đoán được icon-only làm gì.
- Test: RPCore 120, RPUI 273 (RPCore +0 test mới cho `Preset.collection`, trực tiếp qua `Codable` round-trip
  sẵn có; RPUI +7 undo/redo + 9 import .xmp + phần còn lại sửa theo API mới) — tất cả xanh, build app Debug
  macOS thành công qua từng đợt.
- **Còn treo, chưa ai xác nhận**: (1) chiều cao 420pt cho panel preset trên tool sheet điện thoại là số đoán,
  chưa đo trên iPhone thật xem có đè `GroupTabRow` không (session hôm nay chỉ test trên Mac); (2) `RPEngineTests`
  hiện **không build được** trên máy user — 1 file test cũ (`FaceReshapeTests.swift`, không đụng gì hôm nay)
  bị compiler timeout khi type-check dưới SDK Xcode mới hơn (macOS 27 xuất hiện giữa phiên, có vẻ do lần accept
  license Xcode) — chưa xác nhận lại được 12 test `LightroomXMPImportTests` (đã xanh lúc viết, trước khi lỗi
  build xuất hiện) qua `swift test` đầy đủ của RPEngine; cần tách nhỏ biểu thức `@Test(arguments:)` trong file
  đó hoặc chờ toolchain, không phải việc của tính năng này.

**Sửa lỗi (2026-09-23) — chọn preset giờ là áp thật, rời panel không mất preset.** User báo lỗi nghiêm trọng: áp
preset xong sang tab Màu để tinh chỉnh thì preset biến mất, panel Màu không hiện thông số preset. Nguyên nhân: bản
2026-09-22 cho "chọn 1 dòng preset" chỉ là **xem thử** (chỉ ghi đĩa khi thả thanh Cường độ), và `onDisappear` của
panel gọi `cancelPresetApply()` trả ảnh về như cũ. Sửa: `selectPresetForApply` (giờ `async`) **áp + ghi đĩa + 1 bước
undo** ngay khi chọn; Cường độ chỉ để tinh chỉnh (kéo xem, thả ghi); rời panel gọi `endPresetApply()` — giữ nguyên,
không revert; muốn bỏ thì Hoàn tác. Chọn preset thứ hai trong cùng phiên panel vẫn blend từ baseline gốc (thay thế,
không chồng), mỗi lần chọn 1 bước undo. Undo/redo đóng phiên blend. Test RPUI viết lại theo hành vi mới (xanh); **đã
tự click trên app Mac**: chọn "Urban Black Orange" → sang Màu → panel hiện đúng Tương phản +45/Vùng sáng +74/HSL…,
file edits trên đĩa có đúng giá trị → Hoàn tác trả về trạng thái trước.

**Cập nhật (2026-09-23) — `BatchQueue`: xuất hàng loạt thật.** Gạch đầu dòng "`BatchQueue` export nền, giới hạn
theo GPU memory, thermal-aware" ở trên giờ đã ship; dialog xuất không còn dòng "1 ảnh · batch: Phase 3":
- `BatchQueue` (RPUI Model, `BatchQueue.swift`) chạy **lần lượt từng ảnh** qua đúng 1 `ExportRunning` dùng chung
  (`MetalExportRunner` → 1 `ExportRenderer`), mỗi ảnh 1 task detached. **Tuần tự chính là giới hạn GPU memory**:
  1 render 24 MP giữ source + tới 2 texture `rgba16Float` full-size (~384 MB), Da + Mắt/Răng ~936 MB scratch
  (ADR-0011); 2 render song song vượt mức iPhone cho app foreground, còn GPU vốn đã bão hoà với 1 ảnh nên chạy song
  song cũng không nhanh hơn — chỉ đẩy đỉnh bộ nhớ lên. Giới hạn nằm ở hình dạng vòng lặp, không phải 1 con số
  concurrency có thể bị chỉnh nhầm thành OOM.
- Ảnh lỗi (đọc edit/giải mã/render/ghi) được ghi lại tên file + lý do, **không dừng cả batch**. Nút "Dừng" dừng
  **sau ảnh đang render** (không bỏ dở giữa chừng; `ExportRenderer` ghi atomic nên không có file dở). Tổng kết:
  "Đã xuất n/N ảnh · k lỗi" / "Đã dừng — xuất n/N ảnh", liệt kê ảnh lỗi, "Hiện trong Finder" chọn sẵn các file (Mac),
  `ShareLink` nhiều file (iPhone).
- **Thermal**: trước mỗi ảnh đọc `ProcessInfo.thermalState`; ở `.serious`/`.critical` thì chờ (đọc lại mỗi 5 s),
  thẻ tiến trình hiện "Máy đang nóng, tạm dừng…". `.fair` **không** dừng (bình thường khi tải dài). Chỉ dừng
  *giữa* 2 ảnh, không bao giờ giữa 1 ảnh. Nguồn thermal inject được (`ThermalStateProviding`) để test.
- Phạm vi trong dialog/sheet: hàng "Xuất" = **Đã chọn (n)** (`FilmstripSelection.selectedShotIDs`, luôn gồm ảnh
  đang mở) hoặc **Cả project (m)**, theo thứ tự project; `{n}` = vị trí trong batch (1-based). Ảnh đang mở: commit
  trước rồi lấy `EditState` trong bộ nhớ như cũ; ảnh khác: đọc `edits/<id>.json` **đến lượt mới đọc** (không giữ
  300 preview/face list cùng lúc). iPhone: thanh "Chọn" ở thư viện có thêm nút "Xuất" mở sheet ngay trên vùng chọn
  (thoát mode "Chọn" sẽ gộp vùng chọn về 1 ảnh, nên phải mở từ đây). `exportActiveShot` giờ là batch 1 ảnh, hành vi
  cũ giữ nguyên (lỗi 1 ảnh vẫn hiện thành message).
- **Khuôn mặt cho ảnh không mở**: giải mã preview đúng cỡ canvas (`ImageDecoder`, cạnh dài 2048) rồi gọi đúng
  `FaceInputProviding` của canvas (`LivePreviewController.faceProvider`, giờ `public`) với cùng content hash ⇒ cùng
  cache key `hash@WxH`; ảnh đang mở dùng luôn `live.faces` nếu phân tích xong. Phân tích lỗi ⇒ xuất không mặt + ghi
  log (đúng như canvas fallback), không đánh lỗi cả ảnh.
- **Mask — nói thẳng**: export 1 ảnh **trước nay đã không** truyền mask toàn khung (cọ mask thủ công — flag đang
  bật mặc định —, "Khoá nền", mask da toàn thân) vì `ExportJob` không có field cho chúng; batch khớp đúng export
  1 ảnh (không thêm, không bớt), nên cả hai **khác canvas** ở chỗ có mask đang hoạt động. Mask cọ lại chỉ sống trong
  session GPU của ảnh đang mở (không lưu đĩa), nên ảnh không mở không có mask để lấy. Đây là gap có từ trước, cần
  1 việc riêng ở RPEngine (thêm mask vào `ExportJob` + lưu mask cọ theo ảnh) — không làm lén trong việc này.
- Log: kênh `export` có 1 dòng/ảnh (`export [i/N] wrote … nodes … ms`, `export [i] <file>: k face(s) on WxH
  (canvas|analysed)`) + dòng tổng batch. `RP_EXPORT_SELFTEST=batch` / `batch:<tên project>` chạy batch cả project
  qua đúng `ExportController` + face provider của app.
- **Đo trên Mac (build Debug thật, ảnh thật "Shoot 2026-09-07 2": DSC00657.jpg 1 mặt, DSC01660.jpg 5 mặt)**: 2/2
  ảnh, 5.9 s cả batch (gồm 0.8 + 0.6 s phân tích mặt lần đầu), render 746 / 563 ms/ảnh, node chạy `color→skin→
  eyesTeeth` / `eyesTeeth`. Đối chứng không mặt (`RP_DISABLE_GROUPS=face`): khác bản có mặt ở 0.66% pixel (>1
  mức, full-res) — đúng vùng mặt; file batch của DSC01660 **trùng từng byte** với export 1 ảnh cùng tấm.
- Test: RPUI 287 (+14 `BatchQueueTests`: thứ tự/đánh số, không bao giờ 2 render cùng lúc, cô lập lỗi, đếm tiến trình,
  dừng, dừng lúc đang nóng, tạm dừng/tiếp tục theo nhiệt, phạm vi, edit từ đĩa vs bộ nhớ, mặt cho ảnh không mở; +
  self-test `batch`), RPCore 120 — xanh. Không đụng RPEngine.
- **Còn treo**: (1) hành vi nhiệt trên **iPhone thật chưa đo** (Mac luôn `.nominal`; chưa biết batch dài trên
  iPhone có chạm `.serious` không, và 5 s poll có hợp lý không) — cần chạy `RP_EXPORT_SELFTEST=batch` trên máy;
  (2) chiều cao sheet iPhone tăng 430 → 480 pt cho hàng phạm vi, chưa xem trên iPhone thật; (3) gap mask ở trên;
  (4) ~~chưa có ETA/thời gian còn lại trên thẻ tiến trình~~ xong 2026-12-24; (5) test cấp scheme (`xcodebuild test`) vẫn bị chặn bởi
  `RPEngineTests` không build (type-check timeout đã ghi ở mục 2026-09-22).
- **Sửa cùng ngày sau khi user thử thật báo "không chọn được nhiều ảnh"**: đúng — màn **Thư viện trên Mac** (lưới
  ảnh, `MacLibraryView`) chưa từng có multi-select (click nào cũng chỉ mở 1 ảnh, dòng đếm ghi cứng "1 chọn"); chỉ
  filmstrip trong màn Chỉnh sửa có ⌘/⇧-click. Lần báo "xong" trước là sai vì chỉ chạy qua `RP_EXPORT_SELFTEST=batch`
  (xuất cả project), không ai đi đường chọn ảnh → Xuất trên UI. Đã sửa: lưới Thư viện dùng chung 1 handler click với
  filmstrip (`EditorModel.handleShotClick`), đếm "N chọn" thật + "Chọn tất cả"/"Bỏ chọn"; viền ảnh chọn thêm rõ hơn
  (0.8 + dấu tick, bản 0.45 cũ gần như không thấy); nút "Xuất" trên toolbar hiện "Xuất N ảnh" và mở dialog ở phạm vi
  "Đã chọn". **Đã tự click kiểm tra trên app macOS thật** (cliclick): Thư viện ⌘-click → "2 chọn" → Xuất → dialog
  "Đã chọn (2)" → "Đã xuất 2/2 ảnh", 2 file JPG có trên đĩa; filmstrip ⌘-click → "3 chọn".

**Cập nhật (2026-09-23) — File xuất giờ giống canvas: mask đi theo vào export.** Đóng gap "Mask — nói thẳng" ở mục
`BatchQueue` ngay trên:
- Canvas dùng đúng 3 mask toàn khung (`LivePreviewController.renderRequest`): **cọ mask thủ công** (`gateMasks`),
  **subject "Khoá nền"** (`gateMasks`, rasterise từ `subjectMask`) và **da toàn thân "Sửa da"** (`bodySkinMask`).
  `ExportJob` có field mới `masks: ExportMasks` (RPEngine, `Export/ExportMasks.swift`) chở cả 3 dưới dạng
  `RenderMask` + `referenceSize` (thường là preview 2048 px). Renderer tự scale **theo từng trục** sang cỡ render
  (mask phủ cả khung; 6000×4000 → 2048×1365 lệch ~⅓ px nếu scale đều), **không đoán**: có mask mà thiếu
  `referenceSize` ⇒ lỗi, tỉ lệ khung lệch > 1 px (ảnh xoay/sai file) ⇒ lỗi. Flag + công tắc của document vẫn đọc
  lúc render qua đúng các hàm canvas gọi (`BodySkinSync.mask`, `BackgroundLock`, flag `manualMask`), nên file và
  canvas đồng ý cả về *có áp* lẫn *áp ở đâu*. `ExportResult.appliedMasks` + log `export [i/N] … masks …`.
- **Ảnh đang mở**: lấy mask của canvas (`LivePreviewController.exportMasks(forContentHash:)`, chụp lúc bấm nút như
  EditState); subject/body chỉ lấy khi canvas đã tính xong (`shotMasksReady`), chưa xong thì tự dựng như ảnh không
  mở. **Ảnh không mở**: `PreviewMaskSource` (RPUI) — cọ đọc từ đĩa; subject qua đúng `SubjectMaskProviding` của
  canvas trên preview decode cùng cỡ, cùng content hash (kiểu `PreviewFaceSource`); body qua `BodySkinMask.make`.
  Subject/body chỉ dựng khi flag **và** công tắc document cùng bật — với flag shipping (cả 2 tắt) export không
  decode thêm gì, chỉ đọc 1 PNG. Không import RPVision/Core ML vào RPEngine.
- **Đổi format project: mask cọ giờ được lưu** — `masks/<shot id>/brush.png` (PNG 8-bit gray, đúng format
  ADR-0019 §8 đã chốt, qua `ProjectStore.saveMask` = `AtomicFileWriter`), ghi sau mỗi nét/undo/redo (encode + ghi
  off main, xếp hàng theo thứ tự), **xoá** khi session rỗng/"Xoá mask"; mở lại ảnh ⇒ PNG nạp làm baseline
  (undo phiên mới không lùi qua nó; header cọ hiện "mask đã lưu"). **Có file ⇔ canvas có mask**. Cố ý **không** ghi
  `perImage["manualMask"]` vào `edits/<id>.json`: undo slider (2026-09-22) sẽ lùi reference mà pixel không lùi theo
  ⇒ canvas và export lệch nhau — đúng loại bug việc này sửa; 1 id cố định/ảnh nên chính file là reference.
  Nét cọ (stroke list) không lưu.
- **Đo**: (a) RPEngine `ExportMasksTests` (GPU, cọ vẽ ở lưới ½ cỡ render): trong vùng cọ 1976/1976 px đổi so với
  bản không chỉnh, lệch so với bản không mask **0.0**; ngoài vùng cọ **0 px** khác bản không chỉnh, trong khi bản
  không mask đổi 28 172 px ở đó (đối chứng có nghĩa); tắt flag ⇒ bằng đúng bản không mask. Da toàn thân: 35 609 /
  76 800 px khác bản chỉ-mặt khi công tắc bật, công tắc tắt ⇒ giống từng bit. (b) **App Mac thật**, DSC00657
  (4000×6000, Sáng da 100), TIFF 16-bit: vùng cọ vẽ kín (65 512 px) **giống từng bit** file xuất không cọ (hiệu ứng
  Da giữ nguyên), ngoài vùng cọ 175 645 px khác (hiệu ứng Da bị cọ chặn — đúng như canvas). (c) Batch "Cả project"
  lúc đang mở ảnh *khác*: file DSC00657 (mask đọc từ đĩa, log `(analysed)`) **trùng từng byte** với export 1 ảnh
  lấy mask từ canvas.
- Kèm: tách bảng `@Test(arguments:)` trong `FaceReshapeTests.swift` thành hằng có kiểu ⇒ **RPEngineTests build lại
  được** (gỡ chặn ghi ở mục 2026-09-22). Test: RPEngine 350, RPUI 297 (+7), RPCore 120 — xanh.
- **Còn treo**: (1) Khoá nền/Sửa da toàn thân chỉ kiểm bằng test GPU + fake provider — cả 2 flag đang tắt mặc định
  nên chưa bấm được trên UI; (2) batch ảnh không mở mà cần subject/body sẽ decode preview **2 lần** (mặt + mask; còn 1 lần từ 2026-12-24) —
  chỉ xảy ra khi bật flag, chưa gộp; (3) PNG cọ khác cỡ preview hiện tại (nếu cỡ preview đổi giữa các phiên bản)
  ⇒ canvas bỏ qua + log, còn export vẫn stretch toàn khung ⇒ lệch trong ca hiếm đó; (4) chưa chạy trên iPhone
  thật (đường ghi `masks/` trong sandbox iOS chưa ai xác nhận).

**Cập nhật (2026-09-23, chiều) — "project = phiên làm việc": nét cọ thành metadata, lịch sử undo + vị trí phiên
lưu vào project** (docs/ADR-0025, addendum cuối ADR-0019)
- **Luật user chốt**: `.rpproj` là 1 phiên làm việc tự chứa (như catalog Lightroom / project CapCut) — gốc, preview
  và **metadata chỉnh sửa** của từng ảnh; mở lại là về đúng như lúc rời. Chỉnh sửa là metadata, không bao giờ nướng
  pixel; dữ liệu dẫn xuất được cache nhưng phải tính lại được. File xuất ra là thành phẩm, không link ngược
  (đã kiểm: export chỉ ghi ảnh + chất lượng, không metadata).
- **Cọ = nét, không còn PNG**: bỏ `masks/<shot>/brush.png` của commit sáng nay. Nét lưu ở
  `edits/<shot id>.strokes.json` (JSON gọn, `formatVersion` 1, `AtomicFileWriter`), toạ độ **chuẩn hoá 0–1** (x theo
  rộng, y theo cao), **bán kính theo cạnh dài**. Mở lại ảnh ⇒ replay nét ở cỡ preview, **trùng từng byte** với lúc vẽ
  (0/73 926 byte lệch). Export **rasterize nét ở đúng cỡ xuất** thay vì phóng mask 2048 px: cọ cứng biên 10–90 %
  0,80 px so với 2,42 px kiểu cũ (cọ mềm mặc định như nhau ~57 px vì biên mềm vốn rộng). Kèm tối ưu đã ghi ở
  ADR-0019 §7: dispatch theo **bounding box** từng lô stamp ⇒ replay 19 nét 405 ms → **17,4 ms**, vẽ 0,168 →
  0,051 ms/điểm, raster 20 nét dài ở 6000×4000 204 ms. Không có project nào trên máy có `brush.png` (thư mục
  `masks/` của project test rỗng) ⇒ không cần dọn; `masks/` không còn được tạo.
- **Lịch sử undo/redo lưu theo từng ảnh**, `history/<shot id>.json`: **1 dòng thời gian** chung cho slider và nét cọ
  (⌘Z, nút toolbar, nút Hoàn tác trong thanh cọ cùng gọi `EditorModel.undo`), "Xoá mask" giờ undo được. Mỗi bước
  là thao tác nghịch; bước "thêm nét" không chép lại nét (chỉ `removeLastStroke`). Giới hạn **100 bước/ảnh**. Dán
  thiết lập / áp preset cho ảnh không mở cũng ghi 1 bước vào lịch sử ảnh đó.
- **Vị trí phiên** `session.json`: ảnh đang mở, nhiều ảnh đang chọn, zoom/pan, tab Thư viện/Chỉnh sửa. Ghi
  **debounce 600 ms** (không ghi mỗi frame khi zoom) + ghi ngay khi rời editor/app ra nền/⌘Q.
- File hỏng/phiên bản mới hơn ⇒ log và coi như rỗng, project vẫn mở.
- **Bấm thật trên app Mac** (build Debug riêng, project "Shoot 2026-09-07 2", đã backup + khôi phục nguyên trạng):
  ⌘-chọn 2 ảnh, mở DSC01660 ở tab Chỉnh sửa, zoom 100 % + pan, kéo "Sáng da" 2 lần (70, 97), vẽ 2 nét cứng ⇒ ⌘Q
  ⇒ mở lại: đúng ảnh, tab, 2 ảnh chọn, 100 %, "2 nét" (log `manual mask replayed: 2 stroke(s) in 2.5 ms`); Hoàn tác
  lùi 2 nét → 2 lần đổi chọn mặt → 97 → 70 → 0, Làm lại tiến lại đủ. Xuất TIFF 16-bit 6000×4000: log `brush: 2
  stroke(s) rasterised at 6000×4000 in 10 ms`; so với bản xuất sau "Xoá mask": trong nét 0 px khác, vòng ngoài nét
  12 418 px khác, biên dốc **0,34 px**.
- Test: RPCore 128, RPEngine 352, RPUI 307 — xanh; build app Debug macOS xanh.
- **Còn treo**: chưa chạy trên iPhone thật (file mới trong sandbox iOS chưa xác nhận); chưa có UI xem lịch sử.

**Cập nhật (2026-12-23) — đợt 1 chuẩn bị Tết: 7 lỗi khi làm hàng loạt**
- **Chọn theo bộ lọc**: "Chọn tất cả" và ⇧-click trong lưới chỉ lấy ảnh đang hiện, không lấy ảnh bị lọc ẩn.
- **EXIF khi xuất** (`ExportMetadata`): giữ giờ chụp, máy, ống kính, thông số chụp, tác giả/bản quyền. Cố ý bỏ GPS và
  số serial. Vẫn không có link ngược về project.
- **Dán/áp preset hàng loạt** (`EditorModel.writeEdits`): ảnh lỗi được nêu tên; file chỉnh sửa không đọc được thì để
  nguyên, không còn bị ghi đè bằng bản trống.
- **Xuất lại** (`edits/<shot id>.exports.json`, `ExportLedger`): ảnh không đổi thì bỏ qua; ảnh có sửa thêm thì theo
  lựa chọn "Giữ cả hai" (mặc định) hoặc "Thay bản cũ". Chỉ ghi đè file do chính project này xuất, cùng thiết lập và
  chưa ai đụng vào. Đổi thuật toán render ⇒ tăng `ExportLedger.renderVersion`.
- **Giữ máy thức** khi xuất (`SystemSleepGuard`). iPhone: chuyển sang app khác vẫn làm batch dừng.
- **Bộ nhớ**: `RenderGraph.releaseIntermediates()` xoá cả cache của node, export luôn nhả kể cả khi lỗi. Đo M1 Pro,
  JPEG 24 MP: GPU còn giữ sau export 963 → 10–20 MB; graph chậm thêm ~17 ms/ảnh. Với ARW, ImageIO tự giữ
  ~1,3–2 GB bộ đệm RAW, không tăng theo số ảnh và hệ thống tự thu hồi khi nghỉ.
- **Thumbnail RAW** lấy preview nhúng: ~16 ms/ảnh thay vì ~230 ms. File RAW đầu tiên mỗi lần mở app vẫn mất ~5 s vì
  macOS nạp bộ xử lý RAW. `PreviewImageCache` giới hạn theo byte, thumbnail và preview tách riêng.
- **Chưa kiểm**: iPhone thật.

**Cập nhật (2026-12-23) — cân bằng trắng tự động, As Shot, chấm điểm trắng, khớp màu theo ảnh mẫu** (docs/ADR-0029)
- Đầu panel Màu; tác động lên các ảnh đang chọn và chỉ ghi Nhiệt độ / Sắc độ (thêm Phơi sáng khi khớp theo da mặt).
- Mặc định khớp theo toàn ảnh: đo trên ảnh thật thì khớp theo da làm đồ trắng ngả hồng khi hai ảnh khác nền.
- Còn lại: khớp phong cách màu (cần tone curve, split toning, HSL đủ ba trục); kiểm trên ảnh trong nhà bị lệch màu thật.

**Cập nhật (2026-12-23) — đợt 2 chuẩn bị Tết: tốc độ thao tác hàng loạt**
- **Canvas** không còn nhảy về 100 % khi chuyển ảnh (viewport vừa đặt lại không được fit nếu hai ảnh cùng kích thước).
- **Áp preset cho ảnh đang chọn**: nút trong panel Preset (theo Cường độ đang đặt) và menu ở đầu lưới Thư viện (100 %).
- **Thumbnail hiện màu đã chỉnh** (`EditedThumbnailRenderer`): chỉ nhóm màu. Da, mặt, mắt/răng cần phân tích mặt từng
  ảnh nên không vẽ ở cỡ 256 px.
- **Hoàn tác / làm lại cả lượt** (`EditorModel+BatchUndo`): cho dán, preset, cân bằng trắng, khớp màu. Ảnh đã chỉnh
  thêm sau đó thì giữ nguyên. Danh sách lượt chỉ nằm trong bộ nhớ; mở lại project thì hoàn tác từng ảnh.
- **Phím tắt Mac** (`EditorKeys`): 0–5, P / X / U, mũi tên, ⌘Z, ⇧⌘Z, ⌥⌘Z (cả lượt). Thư viện: mọi ảnh đang chọn;
  Chỉnh sửa: ảnh đang mở. Lọc theo cờ ở thanh bên.

**Cập nhật (2026-12-23) — preset thành lớp màu riêng (ADR-0030)**
- Cân bằng trắng và phơi sáng của từng ảnh được giữ khi áp preset; preset có cường độ riêng, chỉnh và bỏ được trong
  panel Màu. Dán thiết lập có thêm lựa chọn giữ cân bằng trắng và phơi sáng từng ảnh.

**Cập nhật (2026-12-23) — cắt, làm thẳng, xoay (ADR-0031)**

- Công cụ "Cắt & xoay" trên toolbar Mac, phím R: tỉ lệ, đổi dọc ngang, làm thẳng, xoay 90°, cắt cả lượt ảnh đang chọn.
- Canvas, thumbnail và file xuất dùng chung một phép đổi toạ độ; tẩy vết, cọ và khung mặt vẫn đúng chỗ trên ảnh đã cắt.
- iPhone cũng có công cụ cắt (ADR-0054).

**Cập nhật (2026-12-23) — xuất ảnh**

- Thêm hàng "Làm nét" (Tắt / Nhẹ / Vừa / Mạnh, mặc định Tắt) và cỡ "Dài 1080px"; JPEG mặc định chất lượng 92.
- Sửa lỗi viền: ảnh xuất có thu nhỏ bị sẫm hàng điểm ảnh ngoài cùng (lệch tới 16/255), giờ còn dưới 0,2/255.
- Bỏ ô "Tethering qua cáp" ở thanh bên của thư viện.

**Cập nhật (2026-12-23) — phối màu (ADR-0032)**

- Thêm Điểm trắng / Điểm đen, HSL ba trục, phối màu theo vùng và đường cong vẽ tay; panel Màu chia thành sáu nhóm gập được.
- Nhập `.xmp` đọc được các mục trên. Nhiệt độ màu tuyệt đối trong preset không nhập nữa. Preset nhập từ trước cần nhập lại.
- Chỉnh méo ống kính: xong ở ADR-0043.

**Cập nhật (2026-12-23) — Calibration, đường cong tham số, click trên mặt đã bóp (ADR-0035)**

- Panel Màu có thêm nhóm "Màu gốc (Calibration)"; nhập `.xmp` đọc cả nhóm này lẫn đường cong tham số. Preset nhập từ trước cần nhập lại.
- "Tẩy vết" và chấm điểm trắng trúng đúng chỗ khi Mặt / Đầu đang có chỉnh. Đã bấm thử "Tẩy vết".

**Cập nhật (2026-12-23) — Kết cấu, Độ trong, Khử mù, Viền góc, Hạt phim (ADR-0036)**

- Nhóm "Hiệu ứng" trong panel Màu; nhập `.xmp` đọc cả năm. Viền góc bám theo khung cắt. Preset nhập từ trước cần nhập lại.
- Cọ mask cũng trúng đúng chỗ trên mặt đã bóp.

**Cập nhật (2026-12-23) — Bấm thử trên app thật**

- Đã bấm: tìm mụn 3 ảnh, Dừng, hoàn tác / làm lại cả lượt, Tẩy vết và cọ mask trên mặt đã bóp, Hiệu ứng, Calibration, cắt 1:1 với viền góc, xuất 3 ảnh.
- Sửa: phóng to ở bên "Sau" chạy lệch khỏi con trỏ; vòng Tẩy vết, vệt cọ, khung mặt tràn sang bên "Trước"; thông báo nhập ảnh che hai tab và còn tiếng Anh; nhãn thư mục xuất ghi `~/Documents` trong khi file nằm trong thư mục riêng của app.
- Tìm mụn: nhận thêm nốt nằm sát nhau, không còn nhầm lỗ mũi là nốt ruồi (ADR-0034).
- Nhớ thư mục xuất sau khi mở lại app: xong cùng ngày, xem "Nhớ thư mục xuất" bên dưới.

**Cập nhật (2026-12-23) — tráng RAW (ADR-0033)**

- Trên Mac, Phơi sáng / Nhiệt độ / Sắc độ của ảnh RAW chạy thẳng trong lúc tráng RAW; canvas, thumbnail và file xuất dùng chung.
- Ảnh RAW đã chỉnh từ trước giữ nguyên màu. Tự động, Khớp màu và chấm điểm trắng được dò lại trên ảnh tráng thật.
- iPhone đã đo và bật (ADR-0055). Chưa có: hiện số Kelvin thật.

### Phase 3B — Share Extension "Mở với RetouchPro" (~1.5–2 tuần, chạy song song Phase 3)

Hướng kỹ thuật và UX đích **đã chốt với user** (`docs/HANDOFF-remaining-features-2026-09-10.md` §4.1) — phần dưới
là chi tiết kỹ thuật xác nhận lại qua research, không phải quyết định mới cần hỏi. Không phụ thuộc RenderGraph/
Vision nên làm song song Phase 3 được, không đụng file nào Phase 3/6 đụng tới.

1. **Xcode**: thêm 1 target Share Extension mới (**chỉ iOS/iPhone** — iPadOS đã loại khỏi phạm vi §0.2, và Share
   Extension từ Photos.app trên macOS cũng không phải nhu cầu ở đây, `App/RetouchPro-macOS.entitlements` không
   đổi). `NSExtensionActivationRule` lọc ảnh qua `NSExtensionActivationSupportsImageWithMaxCount = 1`.
2. **App Group** `group.com.duynguyen.RetouchPro...` — thêm `com.apple.security.application-groups` vào đúng 2
   nơi: `App/RetouchPro.entitlements` (target iOS chính, hiện **chưa có** key này — đã đọc trực tiếp file xác
   nhận) và entitlements riêng của target extension mới. Container chung của App Group là chỗ extension ghi tạm
   ảnh trước khi app chính đọc.
3. **Handoff extension → app**: dùng đúng API hỗ trợ chính thức — `NSExtensionContext.open(_:completionHandler:)`
   gọi URL scheme (`retouchpro://open?...`). **Không dùng `NSUserActivity`/Handoff** — đó là cơ chế continuity
   liên-thiết-bị khác hẳn, không phải đường extension→containing-app.
4. **App chính nhận URL**: đi qua đúng `ShotIngestor`/pipeline `.rpproj` sẵn có (tái dùng `PhotosImporter`/ingest
   code hiện tại, không viết đường ingest riêng) → tạo project mới, tên = `ProjectLibrary.suggestedProjectName()`
   (đã có sẵn, xem mục "1 câu hỏi cũ đã tự giải quyết được" ở trên) → điều hướng thẳng `EditorView` với shot đó đã
   chọn — cần route mới ở `RetouchProRootView`/`EditorModel` cho cả 2 case: cold-start và app đang chạy nền.
5. **Test — không dùng được `devicectl process launch` như các task khác** (Share Extension không có bundle ID
   launch độc lập, chỉ được người dùng gọi từ Share Sheet của app khác). Hai đường: (a) thủ công — cài qua
   `devicectl install app` như thường, người test tự mở Photos → Share → chọn RetouchPro; (b) tự động — thêm
   **1 target XCUITest mới** (project hiện **chưa có** UI test target nào) lái `XCUIApplication` mở host app
   (Photos hoặc host test riêng) → trigger share sheet → tap icon RetouchPro, chạy được cả Simulator lẫn máy thật
   qua `xcodebuild test`. Việc "vào thẳng editor, cold-start lẫn app đang chạy nền" nên có test XCUITest riêng
   cho từng case, đúng yêu cầu ở HANDOFF §4.1 mục 5.
6. Không có số đo "measure before ship" (không phải thuật toán mask/landmark) nhưng **cần một pass `reviewer`
   độc lập** theo policy mới (`.claude/agents/reviewer.md`): đây là bề mặt entitlement/data-sharing, nằm đúng
   trong danh sách "luôn review" dù không phải render code.

### Phase 4 — ~~Tethered import~~ — ĐÃ BỎ (2026-09-30)
User quyết định bỏ hẳn tethering (spike T1 `IOUSBHost` + Sony PTP, `PTPStack`, `RPCamera`, `CaptureView`). Import vẫn
qua Files / Photos / MTP / thẻ nhớ như Phase 1. Nội dung khả thi cũ giữ ở §1.1 làm lịch sử, không còn là việc phải làm.

### Phase 5 — Xử lí mụn (viết lại 2026-09-30)
- (2026-12-25: trang điểm và tóc có lại theo cách khác, ADR-0059 và ADR-0061.)
- ~~Makeup sliders~~, ~~hair: bóng, tối/sáng, đổi màu~~ — **đã bỏ 2026-09-30** (user: "làm chán", không merge; code
  chỉ còn trên nhánh `feat/5-hair-sliders` / `feat/5-makeup-sliders` / `feat/5-hair-makeup-ui`).
- Còn lại: **xoá mụn tự động + tẩy vết bằng tay**. User chọn tập trung vào đây.

Thiết kế (3 bước, cùng dùng 1 kernel heal; làm tuần tự, mỗi bước 1 coder task, click thử bản Mac trước khi sang bước sau):

- **M1 — Kernel heal + node** `BlemishHealRenderNode`, `RenderStage.blemish = 150` (sau Màu, **trước** Da: làm mịn chạy
  trên da đã sạch mụn; trước warp: toạ độ vết là toạ độ ảnh gốc). Đầu vào: danh sách vết `(tâm, bán kính)` chuẩn hoá
  theo cạnh dài ảnh — độc lập độ phân giải, preview và export dùng chung. Cách heal kiểu "spot healing" không cần model:
  tầng tần số thấp = nội suy màng (membrane/push-pull) từ vòng biên quanh vết; tầng tần số cao = vân da chép từ patch
  lân cận tốt nhất (thử ~8 hướng ở khoảng cách 2–3 r, chấm điểm theo độ giống tần số thấp của vòng biên và không đè vết
  khác); mép vết feather. Có reference `Double` + golden test ≥ 45 dB, identity khi danh sách rỗng, pixel ngoài vùng vết
  bit-exact — đúng mẫu ADR-0011. **Không LaMa ở đợt này** (model ~200 MB, chỉ đáng cho vùng lớn) — để sau nếu vết
  lớn heal không đạt.
- **M2 — Tẩy vết bằng tay**: tool "Tẩy vết" trên toolbar (`EditorChrome.MacTool.heal`, hiện `isPlanned`) hoạt động
  thật: click lên canvas → thêm 1 vết (bán kính mặc định theo độ rộng mặt nếu có mặt, không thì theo cạnh ảnh; chỉnh
  cỡ bằng phím `[` `]`), click lại vết đã có → gỡ. Lưu trong `PerImageState` (không đi theo preset) dưới dạng metadata,
  đúng ADR-0025, có undo/redo. Dùng được cả ngoài mặt (vết trên cổ, tay, nền).
- **M3 — Mụn tự động**: rail "Mụn" (`acne`) hết khoá, panel 1 slider "Mụn" 0–100 (0 = identity). Detector chạy **một
  lần mỗi ảnh** (cache cùng `FaceAnalysis`): trong mask da BiSeNet trừ lề mắt/mày/môi/cánh mũi, DoG đa tỉ lệ (tỉ lệ
  theo độ rộng mặt) trên luma + kênh đỏ (Lab a*) → danh sách vết ứng viên có điểm; slider = ngưỡng độ nhạy, kéo không
  phải phân tích lại. Vết tự động gỡ bằng tool Tẩy vết → lưu vào danh sách loại trừ. Cờ `blemishAuto` mặc định tắt
  tới khi đo precision/recall trên ảnh mụn thật.
- **Trạng thái 2026-09-30 — M1 + M2 xong** (docs/ADR-0028): `BlemishHealRenderNode` (stage 150, cờ
  `blemishHeal`, app bật mặc định — node không active khi chưa có vết), `BlemishShaders.metal` (2 pass:
  chọn patch 16 ứng viên / composite), vết lưu ở `perImage.blemishSpots` (không đi theo preset/paste, undo/redo
  + lưu qua `commitEditState`). Số đo (`Research/bench/p5-blemish-heal-macos.json`, Mac): golden **154.1 dB**
  trong vùng vết (bar 45), 0 pixel đổi ngoài vết, rỗng = passthrough bit-exact, blob tổng hợp: tương phản luma
  −0.195 → −0.0004, đỏ +0.102 → +0.0003, vân da giữ nguyên (high-pass std 0.0126 vs 0.0124); 20 vết 2.9 ms
  @2048 px / 9.0 ms @24 MP. Test: RPEngine 362, RPUI 314, full `xcodebuild test` macOS pass. Click thật trên
  bản Mac: ARW a6300 trong "Shoot 2026-09-07", 3 vết trên da + 1 vết ngoài mặt (nút áo — biến mất sạch ở
  "Sau"), undo/redo, click pane "Trước" để gỡ, mở lại project giữ nguyên vết. Còn nghi: (1) có Mặt/Đầu warp thì
  click ở "Sau" lệch vài px (vết là toạ độ trước warp); (2) preview và export có thể chọn patch khác nhau cho
  cùng vết; (3) chưa có ảnh mụn thật nên chất lượng heal trên mụn thật chưa đo; (4) tool chỉ có trên Mac (iPhone có từ 2026-12-24, ADR-0054).
- **Trạng thái 2026-12-23 — M3 xong trên Mac** (docs/ADR-0034): panel "Mụn" (rail Da) có nút "Tìm mụn" (chạy trên các ảnh đang
  chọn), thanh "Mụn" 0–100 và công tắc "Xoá cả nốt ruồi". Đo trên 11 ảnh RAW của user ở mức mặc định: 41 nốt, 2 nốt
  sai, thấy 33/36 nốt đã dán nhãn. Không dùng cờ `blemishAuto` vì chưa bấm nút thì không có gì chạy. Còn thiếu: ảnh
  mụn nặng (mụn mọc thành cụm chưa được đo), chưa đo trên iPhone, 11 ảnh RAW tìm hết 19,8 giây (chạy 3 ảnh một lúc).
  Đã click thật trên bản Mac ngày 2026-12-23.
- **Cần user (đã có 11 ảnh, đa số da sạch)**: 5–10 ảnh chân dung **có mụn thật** vào `Research/data/acne/` để chỉnh ngưỡng detector M3 (đánh nhãn
  tay vài ảnh, đo precision/recall, "measure before ship"). M1/M2 không cần — thử được trên ảnh a6300 sẵn có.

### Phase 6 — Nâng cao (viết lại 2026-09-11, theo thứ tự phụ thuộc)

Base cũ (Tóc con bay/flyaway hair qua LaMa, background clean, Canon/Nikon trong PTPStack, iCloud sync) giữ
nguyên, không nghiên cứu lại lần này. Phần mới là 13 mục rail khoá từ turn 3 (`docs/HANDOFF-remaining-
features-2026-09-10.md` §2.2) — viết theo **tầng phụ thuộc** thay vì danh sách phẳng, vì một nửa số mục chỉ làm
được sau khi hạ tầng dùng chung xong.

**6.0 — Spike go/no-go cho nhóm body reshape (S5, ~1.5 tuần, làm trước 6.4)**

Giống mẫu spike T1 của Phase 4: đo trước khi cam kết effort. Câu hỏi: cơ thể chỉ có ~19-21 khớp thưa từ
`VNDetectHumanBodyPoseRequest` (2D, iOS 14+) / `VNDetectHumanBodyPose3DRequest` (3D mét, iOS 17+) — so với 478
điểm dày của `FaceReshape` — có đủ làm control point cho MLS warp cơ thể không, hay bắt buộc cần mesh cơ thể
dày kiểu SMPL (không có đường convert on-device sẵn có, sẽ là một dự án model-conversion mới ngang hoặc nặng
hơn S1/S2). Hướng đo: `VNGeneratePersonSegmentationRequest` lấy silhouette → dò biên (`VNContoursRequest` hoặc
trace Metal/CPU) → gắn control point MLS dọc biên đó thay vì chỉ tại khớp → so lệch với ground-truth thủ công
trên vài ảnh thật. Pass: warp không tạo méo/blob ở vùng giữa hai khớp liền kề. Fail: ghi rõ lý do, xuống thang
độ tham vọng của 6.4 (xem dưới) thay vì cố làm tiếp không đo.

**6.1 — Hạ tầng dùng chung (làm trước mọi tool cần vùng chọn cục bộ)**

| Hạng mục | Mục tiêu | Kỹ thuật | Effort |
|---|---|---|---|
| Cọ mask thủ công | Vẽ/xoá 1 mask cục bộ (brush add/subtract) rồi áp slider chỉ trong vùng đó — tiền đề bắt buộc của "brush heal/clone" trong Mụn (Phase 5) và mọi "chế độ Thủ công" sau này | Stroke = vector `(điểm, áp lực)`, KHÔNG dùng PencilKit (`PKCanvasView` không hợp mục đích mask, mutate `PKStroke` phá `UndoManager` theo tài liệu Apple) — tự bắt `UITouch`/`NSEvent`, rasterize bằng compute shader (splat tròn mềm, falloff) vào texture `r8Unorm` ngoài màn hình, add/subtract là cờ blend-mode của kernel. Undo = replay lại danh sách stroke từ đầu (rẻ ở độ phân giải mask, không cần snapshot texture). Gate node hiện có bằng đúng pattern `MaskRasteriser`/`RenderMaskKind` đã có từ ADR-0009 (nhân mask vào coverage trước khi composite) — không phải kỹ thuật mới, chỉ thêm 1 nguồn mask nữa. Lưu trữ (**sửa 2026-09-23, thay cách PNG cũ — xem ADR-0019 addendum + ADR-0025**): mask là metadata, không phải pixel — lưu **danh sách nét** (toạ độ chuẩn hoá 0–1, bán kính theo cạnh dài) vào `edits/<shot id>.strokes.json` cạnh snapshot chỉnh sửa, dựng lại mask ở độ phân giải cần dùng (preview khi mở, độ phân giải thật khi xuất); không còn `masks/*.png`. | ~1.5-2 tuần |
| Khoá nền (background lock) | Chặn hiệu ứng lan ra nền, cần subject mask | `VNGeneratePersonSegmentationRequest` (iOS 15+/macOS 12+) — khác hẳn pipeline BiSeNet/BlazeFace hiện có của RPVision (bài toán foreground/background, không phải face parsing), dùng thẳng request có sẵn của Vision, không cần convert model mới. `qualityLevel` `.fast`/`.balanced`/`.accurate` — Apple khuyến nghị `.fast` cho tương tác, `.accurate` có độ trễ đáng kể; **chưa có số đo trên A-series/iPhone**, phải bench như mọi node khác trước khi bật mặc định. Output alpha mask gate y hệt pattern `MaskRasteriser`. Có thể làm **trước** cọ mask vì đơn giản hơn (không cần input vẽ tay) và tự nó validate luôn con đường "mask ngoài-mặt gate node" mà cọ mask cũng cần. | ~0.5-1 tuần |

**6.2 — Việc rẻ, không phụ thuộc 6.1 (làm sớm được, song song 6.0/6.1)**

| Hạng mục | Mục tiêu | Kỹ thuật | Effort |
|---|---|---|---|
| Tạo khối (Contour) | Tô sáng/tối theo khối mặt (gò má, sống mũi, hàm) theo mesh, không toàn khung | Xác nhận đúng hướng đã đoán ở HANDOFF: `ColorRenderNode` hiện tại của Auto D&B **đã global, chưa mask** (đọc code xác nhận). Chỉ cần thêm: vài mask ellipse/radial mềm neo tại index landmark 478 điểm sẵn có (tam giác gò má dưới mắt, đường sống mũi qua `tNasion`/`tNoseTip` `FaceReshape` đã tính, dải hàm theo oval mặt), rồi nhân mask đó vào đúng công thức dodge/burn LUT đã có. Không landmark mới, không model mới, không kernel Metal họ mới. | ~0.5 tuần |
| Đầu (Head reshape) | Warp cả khung đầu/viền tóc, không chỉ landmark mặt | Vision không có API viền đầu/tóc riêng, nhưng RPVision **đã có** — `FaceParsingClass.hair`/`FaceParsingGroup.hair` từ BiSeNet (ADR-0006/S2). Dò biên ngoài của mask tóc (`VNContoursRequest` hoặc trace CPU/Metal) làm control point MLS thêm, kết hợp mở rộng vòng oval mặt (478 điểm) ra ngoài theo tỉ lệ neo vào biên tóc đó — cùng họ với `FaceReshape` (identity handle + vùng trọng số) hơn là một bài toán model mới. Cần vòng đo mới kiểu ADR-0010 (chưa có ground-truth viền tóc trên ảnh a6300 thật). | ~1.5 tuần |
| **Sửa da — đồng bộ da toàn thân** (nghĩa chốt 2026-09-11) | **Không phải bộ slider mới.** Mở rộng đúng 8 slider Da hiện có (Mịn da, Giữ texture, Đều màu da, Khử đỏ, Khử bóng dầu, Sáng da, Quầng thâm, Nếp nhăn) từ mask-chỉ-trong-mặt ra một mask da-toàn-thân, dùng **cùng giá trị** người dùng đã chỉnh cho mặt — để da cổ/vai/tay lộ trong khung không bị lệch tông/độ mịn so với mặt vừa beauty. | Mask da hiện có (BiSeNet, ADR-0006) chỉ chạy trên **crop quanh mặt**, không phủ toàn khung — cần một mask "da" full-frame mới, khác nguồn. Rẻ nhất, không cần model mới: **skin-color classification cổ điển** (ngưỡng theo không gian màu YCbCr/HSV, kỹ thuật CV kinh điển, không phải deep learning) chạy toàn ảnh; đo IoU trên bộ ảnh test nhiều tông da khác nhau trước khi ship, đúng "measure before ship" (giống phương pháp đo của S2). Có thể **cộng thêm** (không bắt buộc) `VNGeneratePersonSegmentationRequest` (Khoá nền, 6.1) để loại false-positive nền màu da (gỗ, cát, tường be) — v1 ship được chỉ với ngưỡng màu, v2 cộng segmentation khi 6.1 xong. Mask da-toàn-thân và mask da-mặt (BiSeNet) phải **hợp nhất mượt** (feather ở cổ) để không lộ đường biên hai mask ráp lại. Wrinkle kiến trúc đáng ghi chú: `SkinRenderNode` hôm nay chỉ nhận mask **theo từng mặt** (`FaceRenderInput`/seam `faces`), còn mask da-toàn-thân là **whole-frame, không theo mặt** — cần mở seam để node nhận thêm 1 mask phụ whole-frame, hợp nhất trước khi dispatch (không phải viết kernel mới, `SkinRenderNode`'s kernel đã đo 79 dB, chỉ đổi input mask). UI: một toggle (không phải panel slider riêng) — chi tiết UI chốt lúc build. | ~1-1.5 tuần, không phụ thuộc 6.1 (Khoá nền là nâng cấp tuỳ chọn, không chặn) |

> 2026-12-24: Tạo khối, Sửa da và Đầu đã bật trên Mac và iPhone (ADR-0045, 0049, 0050, 0055). Ba mục trạng thái dưới đây là của
> 2026-09-21; các chỗ ghi "vẫn tắt" chỉ còn đúng với mặc định trong gói RPEngine, app thì bật.

**Trạng thái 6.2 — Tạo khối (cập nhật 2026-09-21): engine xong + đã có UI, cờ vẫn tắt.**
- **Engine (đã merge, `docs/ADR-0020-contour-sliders.md`)**: 3 slider `contourCheek`/`contourNose`/`contourJaw`
  (0–100, mặc định 0, nằm trong `EditState.SectionKey.face` nên **transfer qua preset**), 11 lobe ellipse mềm
  neo theo mesh 478 điểm, nhân thẳng vào bước dodge/burn LUT sẵn có trong `ColorRenderNode` — không node mới,
  không kernel họ mới. Số đã đo: golden GPU-vs-CPU **162.98 dB**, vùng không thuộc slider đổi **đúng 0**, phủ
  **10.4%** khung (không toàn khung), chi phí biên **0.75 ms** ở preview 2048 px / **3.94 ms** ở 24 MP (Mac M1 Pro).
- **UI (2026-09-21, đợt này)**: rail item "Tạo khối" (con của "Mặt") nay trỏ vào panel riêng
  `SliderPanelLayout.PanelKey.contour` — panel **thứ ba** trên namespace `face`, cạnh "Hình dáng mặt" (15 slider
  warp), với 3 nhãn "Gò má" · "Sống mũi" · "Hàm". UI-only: `EditState`/`Slider`/`FaceSliders`/render node không đổi.
- **`RPEngineFeatureFlags.contourSliders` vẫn mặc định tắt** (thiếu số đo trên iPhone thật, đúng luật
  measure-before-ship). Trong bản dựng cờ tắt: rail item **không khoá**, panel mở được và vẽ đủ 3 slider, nhưng
  nhóm bị disable kèm một câu lý do (`PanelFeatureGate.contourSliders` → `GroupAvailability.blockedReason`) —
  đúng cách panel đã báo "không nhận diện được khuôn mặt", không phải lock kiểu Phase 5. Bật cờ sau này là một
  dòng, không phải một đợt UI. Không có "detection notice" riêng cho Tạo khối: nó là hình học landmark thuần,
  không có gì để *nhận diện hỏng* ngoài chính khuôn mặt.

**Trạng thái 6.2 — Sửa da (cập nhật 2026-09-21): engine xong + đã có UI toggle, cờ vẫn tắt, và lỗ hổng tông da
đậm **vẫn còn** nhưng nay **hiện ra cho người dùng thấy**.**
- **Engine (đã merge, `docs/ADR-0021-whole-body-skin-sync.md`)**: `SkinCore` (port nguyên `skincore.js`, pin
  byte-for-byte bằng fixture chạy Node), `BodySkinMask` (grid 320 px), kernel `rp_body_skin_union` (union mask
  mặt + mask toàn khung, feather 0.150×faceWidth ở cổ, rồi mới tới gates), v2 nhân thêm subject mask từ
  `VNGeneratePersonSegmentationRequest`. Số đã đo (ladder 6 tông, tổng hợp `Research/bench/p6-skin-sync-*.json`):
  khung sạch IoU 0.97–0.99 cho tông I–V; khung lộn xộn v1→v2 0.53–0.61 → **0.87–0.99** (hết leak gỗ/mây);
  chi phí ~17.8 ms classifier ở preview 2048 px + ~17 ms segmentation, **một lần mỗi ảnh**, +0.43 ms/frame cho
  union.
- **Hai tông vẫn 0.000 IoU và không sửa được từ phía này**: tông VI (91,60,17) bị luật Kovac `R <= 95` của
  `SkinCore.skinScore` loại **trước** mọi bước sau (nhân subject mask là phép nhân, không thể cộng lại pixel đã
  bị chấm 0); tông IV trên khung lộn xộn thì gỗ "cướp" calibration ở bước back-projection. Cả hai là giới hạn
  thượng nguồn, ADR-0021 §v2 ghi rõ, **đợt này không đụng tới và không tuyên bố đã sửa**.
- **Vì sao vẫn ship được toggle**: phán quyết review cũ là *"đừng ship thứ hỏng âm thầm với một số người dùng"*.
  Cái đã đổi là **thất bại không còn âm thầm**: `SkinRenderNode.detectionNotice(for:)` (2026-09-16) trả
  "Không phát hiện được da." khi coverage < 0.001, và panel hiển thị đúng câu đó qua
  `SliderSectionDescriptor.notifiesFromNodeNamed` → `RenderReport.notices` → `GroupAvailability`. Có test chạy
  thật trên khung tông VI (không phải mask zero dựng tay) + đối chứng tông III:
  `BodySkinSyncTests.deepToneFramePublishesTheNotice`.
- **UI (2026-09-21, đợt này)**: rail item "Sửa da" (con của "Da") trỏ vào panel riêng
  `SliderPanelLayout.PanelKey.skinFix` — panel **duy nhất không có slider nào**, chỉ 1 toggle
  "Đồng bộ da toàn thân". Không nhét dòng toggle vào panel "Mịn da"/"Kiềm dầu" vì notice sẽ disable luôn 7
  slider mịn da vốn **vẫn chạy đúng trên mặt** khi chỉ mask thân hỏng.
- **Giá trị toggle là của tài liệu, không phải của bản dựng**: `RPEngine.BodySkinSync` →
  `EditState.sections["mask"]["bodySkinSync"]` (vắng = tắt), cùng namespace với "Khoá nền", **transfer qua
  preset**. Cờ build trả lời "bản dựng này có hiệu ứng không", toggle trả lời "ảnh này người dùng có muốn
  không" — cần cả hai, gặp nhau ở `BodySkinSync.mask(for:bodySkinMask:)` lúc dựng `RenderRequest` (giống
  `BackgroundLock.gateMasks`), nên `SkinRenderNode` và 79.0 dB của nó không đổi một dòng.
- **`RPEngineFeatureFlags.bodySkinSync` vẫn mặc định tắt**: chưa có số trên iPhone thật, và ở đây rào cao hơn
  Tạo khối — Simulator **không chạy được** `VNGeneratePersonSegmentationRequest`, nên ~35 ms/ảnh chưa từng đo
  trên chip A. Bản dựng cờ tắt: rail không khoá, panel mở được, toggle bị vô hiệu kèm câu
  "Sửa da đang tắt trong bản dựng này — chưa đo tốc độ trên iPhone thật." Thứ tự trả lời trong panel là
  **build → mặt → node**.
- **Toggle vẫn bấm được khi notice đang hiện** (`GroupAvailability.togglesEnabled`): slider bị disable vì kéo
  nó sẽ ghi giá trị không ai đọc, còn toggle là **ý định** của người dùng — phải luôn tắt lại được, kể cả trên
  đúng tấm ảnh mà nó không chạy nổi. Ngoại lệ duy nhất là cờ build tắt.

**Trạng thái 6.2 — Đầu (cập nhật 2026-09-21): engine xong + đã có UI 3 slider, cờ vẫn tắt, notice "không thấy
viền tóc" đã nối, và **sai số preview khi kéo được user chấp nhận** — mục cuối của hàng đợi UI 6.2.**
- **Engine (đã merge, `docs/ADR-0022-head-reshape.md`)**: 3 slider `headSize`/`headWidth`/`headVolume` (0–100,
  mặc định 0, nằm trong `EditState.SectionKey.face` nên **transfer qua preset**), `HairBoundary` trace biên
  ngoài mask tóc BiSeNet (Moore-neighbour, tiêu chí dừng Jacob) + vòng oval mặt mở rộng ra tới hairline, tất cả
  vào **đúng một** `ControlPoints` của `WarpRenderNode` (không pass warp thứ hai). Số đã đo: trace lệch **0 px**
  so với reference NumPy trên 11/11 khung a6300 thật + 7/7 hình synthetic, golden **69.5 dB**, preview 2048 px
  0.825 → 0.912 ms, 24 MP 2.75 → 2.92 ms, silhouette cache 1.50 ms nguội → 0.036 ms nóng.
- **UI (2026-09-21, đợt này)**: rail item "Đầu" (con của "Mặt") nay trỏ vào panel riêng
  `SliderPanelLayout.PanelKey.head` — một panel nữa trên namespace `face` (cùng chỗ với "Hình dáng mặt" và
  "Tạo khối", thành ba panel trên một namespace), 3 nhãn "Thu nhỏ đầu" · "Hẹp đầu" · "Phồng tóc" (ADR-0022 §2). Panel riêng chứ không nhét thêm 3 dòng vào "Hình dáng mặt", **vì lý do không phải
  bố cục**: đây là nhóm duy nhất trên namespace `face` phụ thuộc một *nhận diện*, và notice thì disable đúng
  nhóm nó gắn vào — chung panel thì một người đội mũ sẽ tắt luôn 15 slider warp vốn chẳng cần viền tóc.
  UI-only: `EditState`/`Slider`/`HeadSliders`/`WarpRenderNode` không đổi một dòng.
- **Câu trả lời cho "không có tóc thì UI nói gì" (ADR-0022 để ngỏ)**: `WarpRenderNode.detectionNotice(for:)` →
  `notifiesFromNodeNamed: "warp"` → panel hiện **"Không phát hiện được viền tóc."** Notice **chỉ** gắn vào panel
  "Đầu"; "Hình dáng mặt" dùng chung node `"warp"` nhưng **không** khai báo node, nên 15 slider của nó vẫn bật.
  Có test chạy trên **khung a6300 thật** (đọc mask `.hair` ra từ class 18 `hat` của chính label map — lớp model
  bỏ trống trên các khung không đội mũ, tức một output parsing thật chứ không phải buffer dựng tay), qua
  `RenderGraph.standard`, kèm đối chứng class-17 thật: `DetectionNoticeTests
  .aRealFrameWithNoHairPublishesTheNoticeThroughTheGraph`.
- **`RPEngineFeatureFlags.headSliders` vẫn mặc định tắt** (chưa có số trên iPhone thật — đúng rào ADR-0018 đặt
  cho Khoá nền và hai nhóm 6.2 kia). Bản dựng cờ tắt: rail **không khoá**, panel mở được và vẽ đủ 3 slider thật,
  nhóm bị disable kèm câu "Đầu đang tắt trong bản dựng này — chưa đo tốc độ trên iPhone thật."
  (`PanelFeatureGate.headSliders`). Thứ tự trả lời trong panel: **build → mặt → node**.
- **Quyết định của user (2026-09-21): chấp nhận sai số preview khi kéo, ship như mọi slider khác.** ADR-0022 đo
  MLS round-trip ở lưới preview (65) là **2.3% bề ngang mặt** cho nhóm này, so với <1% của nhóm "Mặt" — vì sai
  số round-trip tăng theo độ dịch chuyển trên mỗi ô lưới, và một lệnh "Đầu" dịch xa hơn một bậc. Ở lưới export
  (129) con số về **0.8%**, tức **ảnh xuất ra vẫn chuẩn**; cái lệch chỉ là preview *trong lúc đang kéo*, tối đa
  ~14 px viền tóc trên khuôn mặt 600 px. User chốt: **không** làm dày lưới preview (sẽ phải sửa
  `RenderQuality.meshGrid` mà nhóm "Mặt" dùng chung → kéo theo một vòng đo lại cho cả ADR-0007/0010), **không**
  debounce/commit-on-release riêng cho 3 slider này (một nhóm hành xử khác mọi nhóm còn lại dưới ngón tay) —
  kéo live y hệt 15 slider bên cạnh. Ghi rõ đây là **đánh đổi có chủ ý** (ưu tiên ship), không phải "không vấn
  đề gì"; đường làm dày lưới vẫn còn đó nếu dùng thật thấy khó chịu.
- **Còn nợ (không đụng đợt này)**: crop parsing vẫn là 1.87× hộp mặt nên 10/11 khung thật bị cắt mất một phần
  viền tóc (3/11 cắt ngang đỉnh đầu) — trần độ chính xác của nhóm, ADR-0022 §"The parsing crop" ghi rõ, muốn gỡ
  thì phải nới `CropRegion` của RPVision và đo lại IoU của ADR-0006.

**6.3 — Phụ thuộc 6.1**

| Hạng mục | Mục tiêu | Kỹ thuật | Effort |
|---|---|---|---|
| Săn chắc (Firm) | Hiệu ứng săn chắc da tay/chân, khả năng cao là **không hình học** | Local-contrast/dodge-burn trên da chi, giống Contour/Auto D&B hơn là warp — cần mask vùng chi, tái dùng silhouette từ Khoá nền (6.1) thay vì tự phân vùng lại. Không cần đợi spike 6.0 vì không đụng hình học. | ~0.5-1 tuần, phụ thuộc Khoá nền |

**Đã cắt khỏi phạm vi (2026-09-11): Xoá vật thể (Object removal).** Quyết định của user — pipeline nhận diện
hiện có của dự án là nhận diện **khuôn mặt** (Vision → BlazeFace → mesh 478 điểm → BiSeNet), không giúp được gì
cho việc chọn/xoá vật thể bất kỳ trong khung; mở rộng LaMa sang "vùng tự do người dùng chọn" sẽ cần dựng nguyên
1 hạ tầng crop/resize/blend + validate-bằng-QA-không-PSNR mới toanh, không tái dùng được gì từ face pipeline —
khác hẳn Mụn (Phase 5) vẫn giữ LaMa nhưng cho vùng mụn **tự động detect trong mask da đã biết**, không phải
chọn tự do; Mụn không bị ảnh hưởng. Không còn là rail item (`RailLayout.swift`), không còn trong SPEC.md.

**6.4 — Phụ thuộc spike 6.0**

| Hạng mục | Mục tiêu | Nếu spike 6.0 go | Nếu spike 6.0 no-go |
|---|---|---|---|
| Thu gọn (slim), Cơ thể (body) | Warp hình học vùng eo/thân | MLS neo theo biên silhouette (kỹ thuật đo ở 6.0), ~2-3 tuần/mục | Giảm phạm vi xuống warp đơn giản quanh 1 bounding-box (kém chính xác hơn nhiều, cần user chấp nhận đánh đổi) hoặc hoãn vô thời hạn — **ghi lại quyết định, không tự chọn nhánh** |
| Căng mọng (plump) | Phóng to cục bộ (ngực/hông) quanh khớp cơ thể | Cùng cơ chế MLS silhouette-anchored, ~2-3 tuần | Cùng đánh đổi như trên |

**6.5 — Tự động v1 (one-tap auto retouch, công thức cố định)**

Phụ thuộc Phase 3 (Preset UI) xong. **Công thức chốt 2026-09-11** (xem "Cập nhật lần 3" đầu §Phase 6): không
đụng nhóm Mặt (an toàn — warp hình học sai tỉ lệ dễ bị chê hơn nhiều so với chỉnh da/màu quá tay, và có thể
chỉnh lại bằng slider thường), chỉ Da + Color (+ Mắt nhẹ) — **Mịn da 30, Đều màu da 20, Sáng mắt 15, Auto D&B
40** là mặc định v1. Kỹ thuật: áp 1 `Preset` cố định qua `EditState.applying(_:mode:)` đã có sẵn
(`RPCore/Preset.swift`) — không phải render mới. Cộng thêm **1 slider "cường độ tổng"** (chốt cùng lúc): sau
khi áp công thức mặc định, 1 thanh trượt riêng scale toàn bộ combo lên/xuống thay vì user phải vào từng slider
— kỹ thuật là nhân hệ số scale [0,1] vào từng giá trị trong `Preset` trước khi `applying`, không phải slider
mới trong `EditState` (không lưu riêng, tính lại mỗi lần user kéo). Effort kỹ thuật ~2-3 ngày.

**Làm lại 2026-12-24 theo yêu cầu user, cách khác hẳn (đo từng ảnh, không D&B toàn khung): ADR-0051.**

**GỠ BỎ 2026-09-28 — tính năng "Tự động" (6.5 + 6.5b) đã bị loại khỏi app.** Test trên ảnh thật: bản 6.5b
(Apple Intelligence đề xuất) để D&B ~50 trên gần như mọi chân dung. "Dodge & Burn tự động" san phẳng độ sáng cục bộ
trên **toàn khung, không theo mask da** (gain 18: ở 50, lệch sáng ~11 % là bị là phẳng hoàn toàn) nên ảnh đục và
ngả vàng (burn gamma theo từng kênh kéo kênh xanh dương xuống ở vùng sáng). Bỏ D&B khỏi công thức thì chỉ còn Mịn da /
Đều màu da / Sáng mắt ở mức nhẹ, ảnh gần như không đổi so với gốc. User: *"loại bỏ tính năng tự động đi!"*.
Đã làm: revert commit mở khoá 6.5 (`04a6c78`), gỡ luôn mục "Tự động" khỏi rail (không để khoá mờ), không merge
`feat/6.5b-auto-metrics` / `feat/6.5b-ai-suggester`. Code 6.5b (số đo `AutoRetouchMetrics`, suggester Apple
Intelligence, bản bỏ D&B) cất ở branch local `archive/6.5b-auto`, không push. Nút "Tự động" trong thư viện Preset
(tự áp preset khi nhập ảnh) là tính năng khác, **giữ nguyên**. Nếu sau này làm lại: D&B phải giới hạn trong mask da
trước, và 6.6 (cá nhân hoá theo khuôn mặt) phụ thuộc tính năng này nên cũng tạm dừng. Phần dưới giữ làm lịch sử.

**Cập nhật 2026-09-23 — 6.5 xong (macOS).** Rail "Tự động" đã mở khoá (`RailPresentation.autoRetouch`),
panel riêng chiếm cùng chỗ với panel slider (Mac: `SliderPanelView`; iPhone: tool sheet), giống cách thư viện
Preset chiếm chỗ. Công thức map vào đúng key thật, **cả 4 đều đã có sẵn slider + engine**, không thêm render
node nào: Mịn da 30 → `skin.smooth`, Đều màu da 20 → `skin.evenTone`, Sáng mắt 15 → `eyesTeeth.eyeBrighten`,
Auto D&B 40 → `color.autoDodgeBurn` ("Dodge & Burn tự động" trong panel Màu, 0…100 một chiều). Code:
`RPCore/AutoRetouch.swift` (công thức + `EditState.applyingAutoRetouch(strength:)` = `Preset` scale sẵn →
`applying(_:mode: .merge)`), `RPUI/Model/EditorModel+AutoRetouch.swift`, `RPUI/Views/AutoRetouchView.swift`.
Quyết định:
- **Phạm vi theo key, không theo section**: chỉ đúng 4 key của công thức bị ghi đè; mọi slider khác user đã
  chỉnh (kể cả key khác cùng section như Khử đỏ, Phơi sáng, và toàn bộ nhóm Mặt) giữ nguyên. Khác thư viện
  Preset (thay nguyên section) vì 4 key không phải một "look" trọn vẹn — áp Tự động mà xoá Phơi sáng của user
  thì vô lý. Trong 4 key đó công thức là sự thật: cường độ `s` → mỗi key = giá trị × `s`, kể cả `s = 0` (key
  bị xoá, về 0); giá trị cũ của user ở 4 key đó lấy lại bằng Hoàn tác.
- **Cường độ tổng không lưu ở đâu**: đọc ngược từ 4 key (`AutoRetouch.strength(in:)`), nên undo/redo/đổi ảnh
  tự đúng vị trí thanh trượt. Nếu user chỉnh tay 1 trong 4 key sau khi áp, panel báo "Đã chỉnh tay" và thanh
  nằm ở hệ số gần nhất; kéo lại sẽ đưa cả 4 về công thức. Không dùng lại phiên blend của panel Preset
  (`PresetIntensityPreview`) vì phiên đó blend từ baseline theo section và phải giữ baseline; ở đây là hàm
  thuần của vị trí thanh trượt — chỉ dùng chung hợp đồng: kéo = preview RAM/GPU, thả = 1 lần ghi = 1 bước undo.
- **Undo**: "Áp dụng tự động" = 1 bước; mỗi lần thả thanh Cường độ tổng = 1 bước (lịch sử per-shot, ADR-0025).
- **"Áp cho N ảnh đã chọn"** có luôn (rẻ): hiện khi filmstrip chọn > 1 ảnh, cùng đường ghi với Dán thiết lập
  (ảnh đang mở qua `commitEditState`, ảnh khác qua `saveEditStateRecordingHistory` → mỗi ảnh 1 bước undo riêng),
  áp ở cường độ đang hiển thị (0 thì dùng 100).
Kiểm chứng: `swift test` RPCore (6 test mới) + RPUI 315/315 pass; click-through app macOS Debug thật trên ảnh
chân dung 3Q6A0510.jpg: mở rail → Áp dụng (canvas đổi, 4 key ghi đúng, key Màu khác giữ nguyên) → kéo về 50
(1 bước undo/lần thả) → Hoàn tác ×4 về đúng JSON trước khi áp (canvas lệch 0 px) → Làm lại ×4 → Xuất JPEG khác
bản xuất trước khi áp (mean |Δ| ≈ 4/255). **Chưa chạy trên iPhone thật** — chiều cao 400 pt của panel trong
tool sheet là số tạm, cần nhìn trên máy.

**6.5b — Tự động bằng Apple Intelligence: phân tích ảnh → đề xuất thông số (chốt 2026-09-23, làm tuần 2026-09-28)**

User (2026-09-23): "không thể áp dụng tự động với các config cứng như thế được". Công thức cố định 30/20/15/40 của
6.5 chỉ là giá trị tạm. Thông số phải do một model **nhìn ảnh rồi đề xuất**. Quyết định của user: **trước tiên chỉ
làm Apple Intelligence**; API cloud (Gemini/Claude qua key) **pending**, chưa làm, và quyết định "AI on-device only"
(§Context) vẫn giữ nguyên.

- **Cơ sở kỹ thuật (đã kiểm tra trong SDK Xcode trên máy, macOS 27 SDK)**: `FoundationModels.framework` có
  `Transcript.ImageAttachment` / `Attachment<ImageAttachmentContent>` nhận `CGImage`/`CIImage`/`CVPixelBuffer`/URL.
  Guided generation (`@Generable` + `@Guide`) ép output thành struct Swift có kiểu, có khoảng giá trị. Đây là con
  đường chính thức để "xem ảnh → trả về bộ slider", không phải parse text tự do.
- **Giữ nguyên phần 6.5 đã ship** (panel Tự động, thanh Cường độ tổng, "Áp cho N ảnh", undo 1 bước/lần thả,
  `AutoRetouch.preset(strength:)`). Chỉ thay **nguồn** của 4 con số (sau này có thể nhiều hơn): tách protocol
  `AutoRetouchSuggesting`. Bản 1 là `FixedRecipeSuggester` (30/20/15/40 hiện có, fallback). Bản 2 là
  `AppleIntelligenceSuggester`. Nếu sau này user mở khoá cloud, chỉ cần cắm thêm một conformance, không phải viết lại.
- **Đầu vào cho model**: ảnh preview đã giảm cỡ **kèm số đo thật** do app tự tính. Model không đoán con số từ
  pixel một mình, vì model ngôn ngữ không biết "Mịn da 30" trong engine này trông ra sao. Số đo lấy từ pipeline có
  sẵn:
  - histogram (thiếu/dư sáng, cháy vùng sáng);
  - trong mask da (BiSeNet): độ gồ ghề texture, độ lệch màu và đỏ;
  - độ sáng lòng trắng mắt so với da;
  - lệch màu da so với trung tính (gợi ý WB).

  Ghi kèm vào prompt định nghĩa và khoảng của từng slider được phép đề xuất.
- **Phạm vi output v1**: nhóm Da + Color (+ Mắt nhẹ), **không đụng Mặt/reshape** (cùng lý do an toàn của 6.5).
  Mỗi trường trong struct `@Generable` có `@Guide` giới hạn khoảng. Model trả thêm 1 câu lý do ngắn, hiện dưới nút
  trong panel để user biết vì sao ra số đó.
- **Khả dụng và fallback**: chỉ có trên máy bật Apple Intelligence (Mac M-series, iPhone 15 Pro+), OS 27+ (app vẫn
  deploy macOS 15 / iOS 18, nên gate bằng `@available` + `SystemLanguageModel.default.isAvailable`). Không khả dụng
  thì dùng `FixedRecipeSuggester` và nói rõ lý do trong panel, không im lặng.
- **Spike đo trước khi ship (measure before ship), ~2-3 ngày**, trên ~20 ảnh chân dung thật của user (có sẵn các ảnh
  đã chỉnh tay trong project làm đối chứng):
  1. **Ổn định**: cùng ảnh chạy 5 lần, độ lệch từng slider.
  2. **Độ trễ**: ms/ảnh trên Mac, và trên iPhone nếu build được.
  3. **Chất lượng**: so với thông số user chỉnh tay trên cùng ảnh, và user xem bằng mắt.

  Ghi số vào `Research/bench/`. Go/no-go dựa trên số đo; không ổn thì ghi lý do và cân nhắc hướng "chỉ số đo +
  luật", không ship bừa.
- **Ghi lại chỉnh tay sau khi auto** (nguồn dữ liệu cho 6.6 cá nhân hoá): khi user sửa lại sau Tự động, lưu cặp
  (đề xuất, giá trị cuối) vào project. Chỉ lưu, chưa dùng.
- **Việc dọn còn treo từ 2026-09-23, làm cùng tuần**: (1) test `UndoRedoTests` thứ tự ghi fail chập chờn khi chạy
  full `xcodebuild test` (chạy riêng 5/5 pass); (2) `AppTests.FaceAnalysisRenderBridgeTests.renderScale` so sánh số
  thực bằng `==`; (3) 4 file Xcode do Xcode tự ghi lại (entitlements macOS có App Group, Info.plist, pbxproj,
  scheme) vẫn chưa commit, **chờ user xác nhận** đã làm bước App Groups và có giữ App Group trên bản Mac hay không.

**Quy trình 6.5b: code trên cloud session, build/test/merge ở local (chốt 2026-09-25)**

Cloud session (Linux, không có Xcode, không có Apple Intelligence, không có ảnh thật) **chỉ viết code + test
unit, không build, không chạy app, không merge**. Mọi thứ cần Mac/iPhone thật (build, click-through, spike đo)
làm ở local session. Ghi đè tạm quy tắc "làm thẳng trên main" cho riêng đợt này: mỗi feature một branch,
local test xong mới merge vào `main`.

| Branch | Base | Nội dung | Ghi chú |
|---|---|---|---|
| `fix/6.5b-test-flakes` | `main` | (1) `UndoRedoTests` thứ tự ghi chập chờn; (2) `FaceAnalysisRenderBridgeTests.renderScale` so số thực bằng `==` → so với sai số | Độc lập, merge trước |
| `feat/6.5b-auto-metrics` | `main` | Struct `AutoRetouchMetrics` + tính số đo từ pipeline có sẵn: histogram (thiếu/dư sáng, cháy), trong mask da BiSeNet (texture, lệch màu, đỏ), lòng trắng mắt so với da, lệch màu da so với trung tính | Không đụng UI |
| `feat/6.5b-ai-suggester` | `feat/6.5b-auto-metrics` (stack) | Protocol `AutoRetouchSuggesting`; `FixedRecipeSuggester` (30/20/15/40); `AppleIntelligenceSuggester` (`FoundationModels`, `@Generable` + `@Guide` giới hạn khoảng, gate `@available` + `SystemLanguageModel.default.isAvailable`, fallback nói rõ lý do); panel Tự động hiện câu lý do; lưu cặp (đề xuất, giá trị cuối) vào project | Merge sau `auto-metrics`; spike đo làm ở local sau khi branch này build được |

Luật cho cloud session:
- Không chạy `xcodebuild`, `swift build`, `swift test`, không cố cài toolchain. Kiểm tra bằng đọc code; test mới
  viết ra nhưng ghi rõ "chưa chạy" trong commit message.
- Không sửa `RetouchPro.xcodeproj`, entitlements, `Config/*.plist` (4 file này đang chờ user ở local). File mới
  đặt trong `Packages/*` (SPM tự nhận). Nếu buộc phải đụng project file thì dừng lại, ghi vào phần bàn giao.
- Không commit/push lên `main`, không merge branch, không mở PR tự merge. Push từng branch lên `origin`.
- Cuối mỗi branch, thêm vào bảng "Bàn giao" dưới đây (trên chính branch đó): file đã đổi, test đã viết, chỗ
  chưa chắc, bước local cần kiểm.

Checklist local session cho mỗi branch (theo thứ tự bảng trên):
1. `git fetch && git checkout <branch>`; branch stack thì rebase lên `main` mới sau khi branch base đã merge.
2. `swift test` các package bị đổi + `xcodebuild test` app scheme (macOS). Test flake: chạy full 5 lần liền.
3. Build + click-through macOS Debug thật (cliclick), đúng luật "verify UI by clicking". Riêng `ai-suggester`:
   chạy spike 6.5b (ổn định 5 lần/ảnh, ms/ảnh, so với chỉnh tay trên ~20 ảnh) → `Research/bench/`.
4. iPhone thật chỉ khi user yêu cầu (chiều cao panel Tự động trong tool sheet vẫn là số tạm).
5. Pass → merge `--no-ff` vào `main`, xoá branch local + remote, dọn DerivedData/`.build-*`; cập nhật trạng
   thái trong bảng Bàn giao. Fail → ghi lỗi vào bảng, sửa ngay trên branch đó.

Bàn giao (cloud điền, local cập nhật trạng thái):

| Branch | Trạng thái | File đổi / test mới | Local cần kiểm |
|---|---|---|---|
| `fix/6.5b-test-flakes` | **merged 2026-09-28** — full `xcodebuild test` macOS 5/5 lần xanh (989 test) | `Packages/RPUI/Tests/RPUITests/UndoRedoTests.swift`: `historyIsWrittenBeforeTheChange` chỉ ghi nhận file trong `history/` và `edits/`. Nguyên nhân đoán (đọc code, chưa tái hiện): cùng `AtomicFileWriter` còn chở lần ghi `session.json` debounce 600 ms do `selection` đổi lúc dựng model; full `xcodebuild test` tải nặng thì lần ghi đó chen vào giữa test. `AppTests/FaceAnalysisRenderBridgeTests.swift`: `renderScaleUsesTheLongEdge` (3 chỗ) + `faceWidth` trong `scalingMovesOnlyTheTransform` so với sai số thay vì `==`. Không đổi code app. Chưa chắc: nếu flake còn thì nguyên nhân khác — xem lại mảng `order` trong log fail. | `swift test` RPUI (lọc `UndoRedoTests`); full `xcodebuild test` macOS **5 lần liền**, `UndoRedoTests` + `FaceAnalysisRenderBridgeTests` đều pass. |
| `feat/6.5b-auto-metrics` | **không merge** — tính năng Tự động bị gỡ 2026-09-28; code ở `archive/6.5b-auto` | | |
| `feat/6.5b-ai-suggester` | **không merge** — như trên. Local tìm ra: test RPCore không compile (`recordFinal` gọi trong `#expect`), đã sửa trong archive | | |

**6.6 — Tự động v2: cá nhân hoá theo khuôn mặt đã nhận diện (mới, đề xuất 2026-09-11)**

Ý của user: nếu khuôn mặt trong ảnh đang sửa **trùng với một khuôn mặt đã từng được chỉnh trước đó** (nhận
diện qua nhiều ảnh khác nhau, không giới hạn trong 1 project), "Tự động" nên **gợi ý áp trung bình các thông số
đã dùng cho đúng khuôn mặt đó**, lưu local — khác hẳn cá nhân hoá kiểu "gu chung" (nearest-neighbor theo lịch
sử preset nói chung) đã cân nhắc trước đó cho tab Looks/Mẫu, và **hay hơn** vì đúng ngữ cảnh "chỉnh ảnh cho
khách quen" của 1 app photographer. Phụ thuộc 6.5 (dùng chung cơ chế áp Preset) và cần 1 spike mới trước khi cam
kết effort, vì đây là bài toán khác hẳn mọi thứ pipeline hiện có:

- **Cần model mới: face embedding / re-identification.** Pipeline hiện có (Vision → BlazeFace → mesh 478 điểm
  → BiSeNet parsing) chỉ **detect** (tìm mặt, landmark, phân vùng) chứ không **nhận diện danh tính** (đây là
  mặt của ai). Apple Vision không có API công khai cho việc này (Photos app có "People" nội bộ, không public).
  Cần convert 1 model embedding nhỏ gọn (kiểu ArcFace/MobileFaceNet — biến 1 crop khuôn mặt thành 1 vector,
  cùng người thì vector gần nhau theo cosine similarity) sang Core ML, đúng quy trình `coremltools` đã dùng cho
  BlazeFace/landmark/parsing.
- **Spike S6 (~1.5-2 tuần, go/no-go trước 6.6, giống mẫu S1/spike 6.0):** đo **false-accept rate** (nhận nhầm 2
  người khác nhau là 1 — rủi ro chính, vì áp sai thông số cho người lạ là lỗi rất dễ bị phát hiện, mất uy tín
  1 app ảnh chuyên nghiệp) và false-reject rate trên ảnh thật. **Rủi ro logistics cần lường trước**: bộ ảnh test
  hiện có (`Research/data/`) nhiều khả năng chưa có đủ "cùng 1 người, nhiều ảnh/buổi chụp khác nhau" để đo —
  khác spike 6.0 (chỉ cần ảnh người bất kỳ) hoặc S1/S2 (so với ground-truth công khai) — có thể cần user chụp/
  cung cấp thêm ảnh test trước khi chạy spike này.
- **Lưu trữ**: kho danh tính (embedding centroid + trung bình trượt các thông số Da/Color đã dùng cho danh tính
  đó) phải ở **ngoài project** (giống store "Của tôi" ở Phase 3, vì 1 người có thể xuất hiện ở nhiều project/
  buổi chụp khác nhau) — Application Support (macOS) / app container (iOS), không phải trong `.rpproj`.
- **Chính sách đã chốt (2026-09-11): gợi ý, không tự áp im lặng.** Khi khớp danh tính đạt ngưỡng tin cậy, hiện
  gợi ý (preview + nút xác nhận) thay vì tự động áp — giảm hậu quả của 1 lần nhận nhầm xuống "user bấm bỏ qua"
  thay vì "âm thầm áp sai thông số". Có thể nới sang tự áp khi đã có đủ số liệu tin cậy thật từ sử dụng, nhưng
  đó là quyết định của một lần sau, không phải v2.
- Effort: ~1.5-2 tuần spike (S6) + ~1-1.5 tuần nối vào "Tự động" (kho danh tính, matching, UI gợi ý/xác nhận)
  nếu spike go ≈ **~3-3.5 tuần**, tách hẳn khỏi 6.5 nên không chặn "Tự động v1" ra mắt trước.

### Cần quyết định — log quyết định (không còn câu hỏi mở, xem "Cập nhật lần 3" đầu §Phase 6)

Toàn bộ câu hỏi mở của bản plan trước (Sửa da, Tự động, Looks "Cho bạn") đã được chốt qua trao đổi 2026-09-11 —
xem "Cập nhật lần 2"/"Cập nhật lần 3" ở đầu §Phase 6 và các mục 6.2/6.5/6.6 tương ứng. Mục này giữ lại làm log,
không còn gì đang chờ; câu hỏi mở duy nhất còn lại trong toàn bộ Phase 6 là kết quả **spike S6** (6.6) và
**spike 6.0** (body reshape) — cả hai là việc *đo*, không phải việc *hỏi*.

Ước lượng Phase 0–3: **~8 tuần** (+ ~3-4 ngày Mẫu/Looks trong Phase 3); Phase 3B (Share Extension): **+1.5-2
tuần**, song song Phase 3; Phase 4: đã bỏ; Phase 6 (turn-3 phần mới, không tính base cũ, Xoá vật thể đã cắt):
**6.0 spike ~1.5 tuần + 6.1 ~2-3 tuần + 6.2 ~3-3.5 tuần (Tạo khối + Đầu + Sửa da) + 6.3 ~0.5-1 tuần (Săn chắc) +
6.4 ~4-6 tuần nếu spike 6.0 go + 6.5 ~2-3 ngày + 6.6 ~3-3.5 tuần nếu spike S6 go ≈ 15-19.5 tuần tuỳ kết quả 2
spike** — số này để chèn timeline tổng, không phải cam kết cứng.

---

## 4. User cần chuẩn bị
1. Cáp/adapter: micro‑USB → Lightning/USB‑C (tuỳ iPad) hoặc card reader; cho Mac: micro‑USB → USB‑C.
2. 10–20 ảnh chân dung thật từ a6300 (JPEG + ARW) cho golden/ground-truth, để vào `Research/data/`.
3. Apple ID có trong Xcode để ký Development (chạy local trên iPad thật; free account đủ, app hết hạn 7 ngày phải build lại; paid account 1 năm).
4. ~~Phase 4: a6300 set USB = PC Remote~~ — Phase 4 đã bỏ 2026-09-30.

---

## 5. Verification
- `xcodebuild test -workspace RetouchPro.xcworkspace -scheme RetouchPro -destination 'platform=macOS'` và
  `xcodebuild test -workspace RetouchPro.xcworkspace -scheme RetouchPro -destination 'platform=iOS Simulator,name=iPhone 17'`
  xanh mỗi phase; hoặc `Scripts/test.sh all`. **`-workspace` là bắt buộc**: với `-project RetouchPro.xcodeproj`,
  xcodebuild bỏ hết test target của local Swift package và báo "There are no test bundles available to test"
  (docs/ADR-0001). Chạy thật trên iPhone của user cho bench.
- Golden render PSNR, eval mask/landmark IoU có control, bench ms/frame và s/ảnh → ghi `Research/bench/*.json`, không đọc screenshot.
- Phase 3: screen-record workflow import → preset → export trên iPhone thật (auto-apply đã gỡ 2026-09-28).
- Log app tại `~/Library/Containers/<bundle>/Data/Library/Logs/RetouchPro/`.

## 6. Nguồn
- IOUSBHost chỉ macOS/Catalyst: https://developer.apple.com/documentation/iousbhost
- USBDriverKit chỉ iPad M‑series: https://developer.apple.com/documentation/usbdriverkit ; WWDC22 https://developer.apple.com/videos/play/wwdc2022/110373/
- iOS chặn vendor PTP qua ImageCaptureCore: https://developer.apple.com/forums/thread/656878
- libgphoto2 a6300: https://github.com/gphoto/libgphoto2/blob/master/camlibs/ptp2/cameras/sony-a6300.txt ; timeout bug https://sourceforge.net/p/gphoto/bugs/1038/
- PC Remote kẹt "Connecting" nếu không handshake: https://docodethatmatters.com/hacking-sony-a6000-for-modernization/
- Rocc (Sony Wi‑Fi, MIT): https://github.com/simonmitchell/rocc
- Cascable a6300 (dự phòng): https://compatibility.cascable.se/sony/a6300/
- MediaPipe Face Landmarker: https://ai.google.dev/edge/mediapipe/solutions/vision/face_landmarker
- Face parsing → Core ML: https://github.com/zllrunning/face-parsing.PyTorch/issues/27
- LaMa Core ML: https://github.com/john-rocky/lama-cleaner-iOS
- Evoto features: https://shotkit.com/evoto-ai-review/

**Thêm (2026-09-11), nghiên cứu Phase 6 chi tiết + Share Extension:**
- Vision person segmentation: https://developer.apple.com/documentation/vision/vngeneratepersonsegmentationrequest ,
  quality levels: https://developer.apple.com/documentation/vision/vngeneratepersonsegmentationrequest/qualitylevel
- Vision person instance mask (multi-person, iOS 17+): https://developer.apple.com/documentation/vision/vngeneratepersoninstancemaskrequest?language=objc
- Vision body pose 3D (iOS 17+), WWDC23 "Explore 3D body pose and person segmentation in Vision"
- LaMa project/paper (FFC, image-wide receptive field claim): https://advimman.github.io/lama-project/
- App Extension Programming Guide — Share: Apple Developer Documentation
- App Groups entitlement (`com.apple.security.application-groups`): Apple Developer Documentation
- `NSExtensionActivationSupportsImageWithMaxCount`: Apple Developer Documentation
- Share Extension UI testing pattern (XCUITest driving the system share sheet): SwiftLee, "Share Extension UI Tests
  written in Swift"

**Cập nhật (2026-12-23) — Thanh "Mặt" chạy hai chiều**

- 15 thanh của nhóm Mặt chạy từ −100 đến 100, số 0 nằm giữa (docs/ADR-0044). Phía dương giữ nguyên như cũ, phía âm là
  chiều ngược lại: mặt đầy ra, cằm dài ra, môi mỏng lại. Dự án và preset cũ không đổi.
- "Đầu" và "Tạo khối" vẫn là 0 đến 100.

**Cập nhật (2026-12-26) — Giao diện đen, chữ trắng (ADR-0063)**

- Cả bản Mac và iPhone: nền đen trung tính, chữ trắng, nút và thanh kéo màu trắng thay cho xanh mint. Mục đang chọn là một ô nổi có viền mảnh.
- Màu chỉ còn ở chỗ mang nghĩa: xong, cảnh báo, sao, vùng cọ tô trên ảnh, histogram và các thanh màu.
- Có menu Cài đặt (⌘, trên Mac, nút bánh răng ở danh sách dự án trên cả hai máy) để chọn giao diện Đen, Xám kiểu Lightroom, Sáng hoặc Theo máy (ADR-0064).
- Các thanh trong "Cơ bản" và tên vùng sáng tối để tiếng Anh như Lightroom (Temp, Tint, Exposure, Contrast...), cả Mac lẫn iPhone.
- Histogram chia năm vùng Blacks, Shadows, Midtones, Highlights, Whites theo năm thanh ánh sáng; rê chuột vào thì hiện tên và số của thanh đó.
- Bản Mac: cột thanh kéo bên phải hẹp lại, từ 340 còn 300, nhường chỗ cho ảnh.
- Icon nền đen ở mọi chế độ của máy; app luôn ở chế độ tối nên màn hình chờ trên iPhone cũng đen.
- Mới xem bằng ảnh chụp dựng ngầm, chưa bấm thử trong app.

**Cập nhật (2026-12-26) — Màu giống Lightroom (ADR-0062)**

- Các thanh màu có cùng tên với Lightroom giờ cho kết quả gần như Lightroom, đo trên 13 preset và 4 ảnh RAW. Ảnh và preset mà user báo lệch: từ 45 xuống 5 trên thang 255.
- Preset nhập từ `.xmp` mang theo cân bằng trắng (chỉ có tác dụng trên RAW), độ hoà của Color Grading và đường cong tham số. Preset nhập từ trước cần nhập lại.
- Tối góc đo lại theo Lightroom: mạnh hơn trước khoảng ba lần ở cùng con số, và giữ sáng bầu trời.
- Ảnh đã chỉnh màu hay tối góc từ trước sẽ trông khác đi.
- Còn lệch: ảnh mù ngược sáng với preset nặng tay, lá cây tối vẫn xanh hơn và ảnh hơi nhạt tương phản hơn Lightroom.
- Chưa click thử trong app.

**Cập nhật (2026-12-25) — Bấm thử trên Mac và iPhone**

- iPhone xuất ảnh RAW chưa chỉnh gì mất 6 tới 11 giây một ảnh, giờ còn 0,5 tới 0,8 giây, ảnh ra gần như giống hệt (ADR-0055).
- iPhone: thanh trượt một dòng ("Làm thẳng", cọ của "Tẩy vết") trước đó không kéo được; bảng mở ra bị cuộn sẵn nửa chừng; hộp xuất ảnh bị cắt trên và bên phải; dấu chọn đè lên nhãn RAW. Đã sửa hết (ADR-0054).
- Bấm một preset gần đáy bảng thì thanh "Cường độ" hiện lên che mất dòng vừa bấm, giờ danh sách tự cuộn cho dòng đó nằm trên thanh. Kích thước ảnh dọc trong hộp xuất và bảng thông tin ghi ngược 6000×4000, giờ ghi 4000×6000.
- Mac: hàng nút con trong nhóm Mặt xuống dòng, trước đó "Tạo khối" nằm khuất ngoài mép.
- Đã bấm trên iPhone: Ống kính, Đầu, Tạo khối, cọ da, vùng da, cọ mask, Tẩy vết và "Bỏ một vết", cắt, preset, chọn nhiều, xuất, dừng giữa chừng, dòng "Còn … giây".
- Đã bấm trên Mac: Ống kính, Đầu. Chưa bấm trên Mac: Tạo khối, "Khử đỏ", "Sáng lên", "Tối đi", "Về vùng tự nhận", dòng thời gian còn lại khi xuất, và các chỗ vừa sửa.
- Tạo khối mạnh hơn và viền mềm hơn, theo ý user (ADR-0058): phần sáng mạnh hơn gấp đôi, phần bóng nhẹ và rộng hơn, cả khuôn mặt không tối đi. Bản đầu tăng cả bóng thì user chê đen mặt. Ảnh nào đã kéo mấy thanh này thì giờ sẽ khác trước.

**Cập nhật (2026-12-25, tối) — Trang điểm, Tóc, cọ tóc con**

- "Trang điểm" (ADR-0059): ba thanh Son, Má hồng, Mắt làm nổi lớp trang điểm mẫu đang có, không vẽ thêm gì. Nút "Hiện vùng trang điểm" tô xanh vùng tìm được.
- "Tẩy vết" có thêm kiểu "Tóc con" (ADR-0060): tô lên sợi tóc bay thì sợi mất, tóc trên đầu giữ nguyên. Nền rối và nét phía sau tóc thì chưa xử lí được.
- "Tóc" (ADR-0061): Bóng tóc, Sáng tóc, Tối tóc. Đổi màu tóc đã bỏ.
- Chưa bấm thử trên app thật.

**Cập nhật (2026-12-24, chiều) — Thanh mặt chỉ đổi đúng vùng (ADR-0056), cọ mask**

- Kéo thanh nào trong "Hình dáng mặt" thì chỉ vùng đó đổi, kể cả khi mặt nhỏ trong khung.
- iPhone có lại nhóm "Ống kính".
- Bảng cọ mask luôn chỉ có "Mịn da" và "Kiềm dầu", không còn các thanh của panel mở trước (ADR-0019).
- Đã so file xuất 24 MP từ iPhone và Mac của cùng một ảnh RAW, đều bấm "Tự động": lệch trung bình 0,5 trên 255.
- Mở ảnh RAW không còn báo nhầm "Không có preview GPU".
- "Viền tím" và "Viền xanh lá" viết lại: chỉ bớt phần màu dư so với hai bên mép, không còn làm loang tua rua đỏ, hoa, lá (ADR-0057).
- "Tự động" khử viền khi ảnh có viền: 2 trong 13 ảnh thử có viền thấy rõ, đúng 2 ảnh đó được khử. Chưa có ảnh nào có viền xanh rõ để thử.
- iPhone ghi đúng kích thước ảnh RAW. Ảnh đã nhập được sửa khi mở dự án.
- iPhone: ảnh RAW đầu tiên sau khi mở app phải chờ iOS 5 tới 10 giây. Trong lúc chờ, thư viện và màn hình chỉnh hiện ảnh nhỏ của máy ảnh (file Sony), app mở sẵn RAW ở nền (ADR-0055).
- iPhone: xuất 33 MP tốn ít hơn khoảng 270 MB bộ nhớ.
- Đã bấm thử trên Mac với 11 ảnh RAW: "Tự động" cả lượt (khoảng 1 giây mỗi ảnh, chạy lại ra y hệt), "Dừng", hoàn tác và làm lại cả lượt, ⌘U; "Tẩy vết" với ⌥, ⌘, ⌫; "Đặt lại" rồi ⌘Z; nhớ thư mục xuất khi rút và cắm lại ổ rời.
- Sửa: tô bằng "Sao chép", hoặc "Vá" có lấy mẫu, xong thì phím ⌫ và nút "Bỏ vết này" không ăn vào vết vừa tô.
- Xuất hàng loạt trên Mac nhanh gấp 2,4 lần (ADR-0033): 13 ảnh RAW từ 19,8 giây còn 8,3 giây trên M1 Pro, file ra giống hệt từng byte. Trước đó mỗi ảnh được giải mã thừa một lần chỉ để biết kích thước; giờ còn chuẩn bị ảnh kế trong lúc xuất ảnh trước. iPhone gần như không đổi.
- Xuất ảnh báo "Còn khoảng 7 phút", tính từ 12 ảnh vừa xuất gần nhất, hiện sau ba ảnh đầu. Cả Mac lẫn iPhone; đã bấm thử trên iPhone.
- Ảnh có bật "Sửa da" giờ chỉ đọc ảnh xem trước một lần cho cả tìm mặt lẫn tìm da: khoảng 0,68 giây xuống 0,58 giây mỗi ảnh RAW trên M1 Pro (chưa tính thời gian của model).

**Cập nhật (2026-12-24) — iPhone: ảnh toàn màn, ít bước hơn (ADR-0054); RAW và ba nhóm còn lại đã bật (ADR-0055)**

- Mở ảnh ra chỉ thấy ảnh đang sửa, đặt ngón tay lên thì thấy ảnh gốc. Màu ghim bên trái, Tự động ghim bên phải; chạm nhóm nào thì bảng nhóm đó mở, chạm lần nữa thì đóng. Vuốt ngang để đổi ảnh.
- Bỏ Ống kính (đã đưa lại, ADR-0056 cùng ngày), các nhóm chưa dùng được và nút "Nữ" (không có tác dụng gì) khỏi iPhone.
- Tráng RAW, Đầu, Tạo khối, Sửa da đã đo trên iPhone 16 Pro và bật. Trước đó iPhone xuất file RAW 24 MP ra chỉ 1080×1616.
- Lần đầu mở RAW của mỗi dòng máy ảnh có thể chờ 5 giây khi iPhone không có Wi-Fi.
- Bạn thử và báo hai lỗi, đã sửa: ảnh bị kéo dãn khi bảng mở hoặc đóng; danh sách thanh trượt khó cuộn dọc (giờ chỉ kéo ngang mới đổi số, hàng thấp hơn). Vuốt đổi ảnh trước đó không chạy, cũng đã sửa.

**Cập nhật (2026-12-24) — Công cụ của Mac lên iPhone (ADR-0054), icon app**

- iPhone có thêm Tự động, Cắt & xoay, Tẩy vết, Chấm điểm trắng, Hoàn tác và Làm lại. Một ngón là của công cụ, hai ngón phóng và kéo ảnh; nút "Chọn nguồn", "Chọn vết" thay cho ⌥ và ⌘.
- Cọ mask và cọ da trên iPhone cũng kéo được ảnh bằng hai ngón khi đang tô.
- Icon: `App/AppIcon.icon` (Icon Composer), một file cho cả macOS và iOS.
- iPhone không có histogram và hai khung, theo ý user.
- Đã cài và mở được trên iPhone thật, chưa thử cử chỉ bằng tay.

**Cập nhật (2026-12-24) — "Tẩy vết" có ba kiểu như Lightroom (ADR-0053)**

- Xoá (máy tự chọn chỗ lấy mẫu), Vá (tự chọn mẫu, hoà màu) và Sao chép (chép y nguyên); tô được thành vệt, kéo được vòng lấy mẫu, giữ ⌥ bấm để chọn mẫu trước.
- Bảng riêng bên phải: cỡ, viền mềm, độ đậm, "Tìm nguồn khác", "Bỏ vết này". Phím Q, ⌫, [ ].
- Các chấm cũ giữ nguyên. Kéo chuột giờ là tô; di chuyển ảnh bằng cuộn hoặc chuột phải.
- Đã click thử trên app thật (2026-12-24): chấm, tô, kéo mẫu, ⌥ chọn mẫu, đổi kiểu, "Tìm nguồn khác", bỏ vết, các thanh trượt, ⌫, [ ], hoàn tác; "Hiện vùng da" với Cọ mask, "Bỏ Cọ mask", "Tìm lại" mụn, "Vùng sáng", "Tự động" cho 3 ảnh và hoàn tác cả lượt.
- Click thử lòi ra ba lỗi, đã sửa: kéo ảnh bằng chuột bị ngược chiều lên xuống (có từ đầu); mục "Màu" vẫn sáng khi mở "Tẩy vết"; "Tự động" làm da ngả cam khi nền là mảng màu xanh lớn (ADR-0051).
- Sau khi user dùng thử: "Xoá" bỏ được cục lồi ở mép da; bấm thường luôn thêm vết, không còn xoá mất vết cũ (⌥ bấm để bỏ, ⌘ bấm để chọn); "Sao chép" giữ ⌥ lấy mẫu rồi tô, thấy kết quả ngay khi đang tô; đổi kiểu không còn đổi luôn vết vừa tô. Đã click thử trong app.
- "Đặt lại" trên thanh công cụ đưa ảnh về như lúc mới nhập (trước đây chỉ đưa thanh trượt về 0, nên vết tẩy, "Mụn", khung cắt và nét cọ ở lại); một lần ⌘Z lấy lại hết. Đã click thử trong app.
- Click thử nốt cùng ngày: "Tự động" trên ảnh nền xanh (da giữ màu), Dừng, ⌘U, ảnh không có mặt; "Sửa da" và "Bớt vùng da"; "Dán, giữ WB"; cọ "Lông tơ" và "Đều màu". Lòi thêm một lỗi, đã sửa: kéo ảnh đang vừa khung làm mất "Fit", nên lần sau mở dự án ảnh hiện nhỏ xíu.

**Cập nhật (2026-12-24) — Vùng sáng theo Lightroom, mụn ở viền mặt (ADR-0052)**

- Thanh "Vùng sáng" đảo chiều cho giống Lightroom: dương là sáng lên, âm là kéo xuống. Ảnh, lịch sử và preset đã lưu tự đổi số khi mở, màu ảnh giữ nguyên.
- Tìm mụn sát viền mặt; xoá vết ở viền không kéo màu nền vào da. Vết trắng chỉ tự xoá khi nằm cạnh nốt viêm, còn lại dùng "Tẩy vết".
- "Hiện vùng da" hiện đỏ nhạt phần da nằm ngoài "Cọ mask", có nút "Bỏ Cọ mask".
- Đã click thử trong app cùng ngày (xem mục "Tẩy vết" ở trên).

**Cập nhật (2026-12-24) — Nút "Tự động" hình đũa phép (ADR-0051)**

- Thanh công cụ có nút "Tự động" (⌘U), chạy cho mọi ảnh đang chọn: cân bằng trắng, độ sáng, vùng sáng / tối, hồ sơ
  ống kính, mụn và da. Mức của từng thanh kéo được đo từ chính tấm ảnh, không phải công thức cố định.
- Không đụng khuôn mặt, preset và các thanh khác. Má hồng, nốt ruồi và lỗ chân lông được giữ.
- Có "Dừng", hoàn tác từng ảnh hoặc cả lượt. Ảnh không thấy mặt thì chỉ chỉnh màu và ống kính.
- Đã click thử trên app thật: từng ảnh RAW, chọn nhiều ảnh, "Dừng", hoàn tác cả lượt, ⌘U, ảnh
  không có mặt.

**Cập nhật (2026-12-24) — Sửa da phân biệt được da với quần áo (ADR-0050)**

- Thêm một model chạy ngay trên máy (MediaPipe, Apache-2.0, 8 MB) để biết chỗ nào là da, tóc hay quần áo. Màu da trong ảnh chỉ còn dùng để làm mép cho sắc, nên váy hồng, áo màu kem hay quạt lá không còn bị tính là da.
- Ảnh có mặt nhỏ thì được chia ô ra xem từng phần. Người bị bước tách người bỏ sót vẫn được tìm theo khuôn mặt.
- Đã xem bằng mắt trên 23 ảnh RAW. Còn sót: lớp lót tay áo màu nâu đỏ và một phần cổ tay áo hồng ở một ảnh, vài bàn tay bị che hoặc quá tối, một mẩu tay áo trắng sát miệng ở 3 ảnh (do model mặt).
- Ảnh nhóm mới thử trên ảnh ghép, chưa có ảnh nhóm thật. Đã bấm thử "Sửa da" trên app ngày 2026-12-24.

**Cập nhật (2026-12-24) — Sửa da chạy được trên Mac (ADR-0049); vòng bấm thử thật**

- "Sửa da" bật trên bản Mac: các thanh trượt Da tác động cả lên cổ, vai, tay. Máy lấy màu da mặt trong chính ảnh đó làm mẫu, nên da ngăm hay da trong bóng đều nhận. Mỗi ảnh có công tắc riêng, mặc định tắt.
- Quần áo cùng màu da vẫn có thể bị tính vào (5 trên 19 ảnh thử); panel có "Hiện vùng da" và "Bớt vùng da" để sửa.
- Đã bấm thử thật trên app: tạo dự án, nhập ảnh, preset `.cube`, phối cảnh, xoay / cắt, tìm mụn, cọ mịn da, khớp màu, áp cho cả loạt và hoàn tác, xuất ảnh. Các lỗi gặp phải đã sửa (commit `8b96bba`).
- Thêm phím ⌘A chọn hết, ⌘D bỏ chọn.
- "Đồng bộ" ở cuối cột phải chép chỉnh sửa của ảnh đang mở sang các ảnh đang chọn như Sync của Lightroom, có "Giữ WB", hoàn tác được cả lượt. Công tắc cũ cùng tên đổi thành "Mọi khuôn mặt", chỉ hiện khi ảnh có từ hai mặt.
- ⌘-click và ⇧-click giữ nguyên ảnh đang mở như Lightroom. Trước đó ảnh vừa bấm sẽ mở ra, nên "Đồng bộ" có thể chép ngược từ ảnh chưa chỉnh sang ảnh đã chỉnh xong.
- Lỗi tìm ra khi bấm thật và đã sửa: file .cube chọn lẻ bị báo không có quyền đọc (chọn cả thư mục thì được); núm thanh trượt nằm ở 0 hoặc 100 không nắm được ở nửa ngoài; bấm đúp "Sao chép" thành dán; đồng bộ hoặc dán sang đúng một ảnh thì không hoàn tác được từ ảnh đang mở; dòng trạng thái cạnh dải ảnh giờ tự tắt sau 6 giây.
- iPhone đã đo và bật "Sửa da" (ADR-0055).

**Cập nhật (2026-12-24) — Nhập LUT `.cube` làm preset (ADR-0048)**

- Nút "Nhập preset, LUT…" nhận cả `.xmp` lẫn `.cube` (LUT 3D), từng file hoặc cả thư mục. LUT nằm trong danh sách
  preset và dùng y như preset: rê chuột xem thử, chỉnh độ đậm, áp cho cả loạt, xoá.
- Dự án tự giữ bản LUT mà nó dùng, nên xoá preset hay mở dự án ở máy khác thì ảnh vẫn đúng màu.
- LUT làm cho video log (S-Log3, Apple Log, D-Log) đặt lên ảnh thường thì sẽ rất gắt; app không tự phân biệt được.

**Cập nhật (2026-12-24) — Nắn phối cảnh (ADR-0047)**

- Panel Ống kính có thêm "Phối cảnh": Dọc, Ngang, Tỉ lệ. Kéo Dọc về âm thì toà nhà chụp ngước lên hết chụm đầu.
  Ảnh không bao giờ bị hở mép, và giữa ảnh đứng yên.
- Chưa có: tự động nắn thẳng, vẽ đường dẫn, phóng to và dịch ảnh sau khi nắn.

**Cập nhật (2026-12-23) — Con mắt: tắt tạm từng nhóm (ADR-0046)**

- Nút con mắt ở đầu mỗi panel tắt tạm nhóm đó mà vẫn giữ số. Ảnh, thumbnail và file xuất đều theo. Kéo lại thanh của
  nhóm thì nhóm tự bật.

**Cập nhật (2026-12-23) — Bật "Đầu" và "Tạo khối" trên Mac (ADR-0045)**

- "Đầu": nhận đủ đỉnh đầu và mũ nhờ một lượt nhận diện khung rộng riêng cho tóc. "Thu nhỏ đầu" không còn kéo theo vai,
  "Phồng tóc" không đẩy chân tóc lên, đầu sát mép ảnh không bị gấp hình.
- "Tạo khối": bóng ở hàm là một dải liền từ mang tai tới cằm.
- iPhone đã đo và bật cả hai (ADR-0055). Độ mạnh chưa có người làm retouch duyệt. Chưa bấm thử các thanh này trên app thật.

**Cập nhật (2026-12-23) — Nhớ thư mục xuất**

- Thư mục chọn trong hộp thoại Xuất được giữ lại cho lần mở app sau, kể cả khi thư mục đã đổi tên hay chuyển chỗ.
- Ổ rời chưa cắm hoặc thư mục đã xoá: hộp thoại nói rõ là không thấy và xuất vào thư mục riêng của app. Cắm ổ lại rồi mở
  hộp thoại là thư mục cũ quay về.
- Đã bấm thử trên app thật, với một ổ rời rút ra rồi cắm lại.

**Cập nhật (2026-12-23) — Giữ để xem ảnh gốc**

- Thanh công cụ có nút "Xem gốc": giữ thì hiện ảnh gốc, thả thì về ảnh đang sửa. Phím `\` cũng giữ và thả như vậy
  (trước đây là bật / tắt), đè chuột lên ảnh cũng thế. Khung hình, mức zoom và vị trí giữ nguyên.
- Mỗi lúc chỉ một nút sáng: đang Hai khung mà giữ "Xem gốc" hay `\` thì Hai khung tắt, ảnh gốc hiện một khung lớn, thả ra
  vẫn một khung. Đè chuột lên ảnh khi đang Hai khung thì không làm gì, vì ảnh gốc đã nằm bên cạnh.
- Nút "Hai khung" (phím Y) đổi giữa một khung lớn và Trước | Sau. App nhớ lựa chọn này.
- Cửa sổ hẹp thì ba nút hoàn tác chỉ còn biểu tượng, chữ không bị cắt.

**Cập nhật (2026-12-23) — Dọn preset**

- Nhập `.xmp` mà trùng tên với preset đã có trong cùng nhóm thì hỏi một lần cho cả loạt: Thay thế (giữ dấu sao),
  Giữ cả hai (thêm số sau tên) hoặc Huỷ. Chưa trả lời thì chưa ghi gì.
- Xoá: chuột phải vào preset, hoặc nút "…" ở tên nhóm để xoá cả nhóm, có hỏi lại. Preset hệ thống đi kèm app nên
  chỉ ẩn, và hiện lại được.
- Thông báo nhập preset nằm cuối khung preset, gọi tên file bị bỏ qua, tự tắt. Thông báo nhập ảnh nằm trên dải ảnh,
  tự tắt; báo lỗi thì ở lại đến khi bấm Đóng.
- Sửa: sau khi nhập `.xmp`, "Lưu preset" chỉ lưu phần màu.

**Cập nhật (2026-12-23) — Ống kính, và Khớp màu thành panel riêng (ADR-0043)**

- Rail: Màu · Khớp màu · Ống kính · Mặt · Da · … Khớp màu không còn nằm trong panel Màu.
- Ống kính: công tắc theo hồ sơ (méo, tối góc, viền màu) đọc từ chính file ARW của Sony, mặc định tắt, bật được
  cho cả loạt ảnh đang chọn; thanh kéo tay cho méo hình, tối góc, viền tím, viền xanh lá. Sao chép và dán mang
  theo, preset thì không.
- Chưa có: hồ sơ cho hãng khác. Đã bấm thử hết, ngày 2026-12-25 trên cả Mac lẫn iPhone.

**Cập nhật (2026-12-23) — Màn hình Mac kiểu Lightroom (ADR-0041), cọ Lông tơ (ADR-0042)**

- Màn hình chỉnh ảnh trên Mac: bên trái là Navigator, preset, sao chép / dán; bên phải là histogram trên cùng rồi tới thanh kéo; thanh kéo nằm gọn một dòng. Thay cho bố cục kiểu Evoto; iPhone giữ nguyên.
- Rê chuột lên preset thì Navigator cho xem thử. Phím Tab ẩn hai bên.
- Panel Màu xếp theo thứ tự của Lightroom, mở đầu là "Cơ bản".
- Nút Màu nằm trên cùng cột công cụ, và app mở lên là vào sẵn Màu, vì chỉnh màu là bước đầu tiên.
- "Cọ da" có thêm "Lông tơ": xoá lông tơ ở chỗ được tô, giữ lỗ chân lông.
- Đã click thử trong app ngày 2026-12-24, có cả cọ "Lông tơ" và phím Tab.

**Cập nhật (2026-12-23) — Cọ da (ADR-0040)**

- Panel Mịn da, Bóng dầu và Mụn có "Cọ da": Mịn da, Khử đỏ, Đều màu, Sáng lên, Tối đi. Tô tới đâu xử lý tới đó, tô lại thì mạnh thêm, có "Tẩy bớt" và "Hiện chỗ đã tô".
- Cọ mịn da giữ lỗ chân lông. "Khử đỏ" và "Đều màu da" không còn làm mất lỗ chân lông.
- Thanh "Mịn da" vẫn làm nhạt lỗ chân lông như trước.
- Đã click thử "Mịn da" và "Đều màu" ngày 2026-12-24; "Khử đỏ", "Sáng lên", "Tối đi" ngày 2026-12-25 trên iPhone.

**Cập nhật (2026-12-23) — Vùng da và màu da (ADR-0039)**

- Ảnh không có đủ mặt: tự tìm vùng da từ cả ảnh; ảnh nào không nhận ra thì tô bằng cọ.
- Panel Mịn da, Bóng dầu và Mụn có "Hiện vùng da", "Thêm vùng da", "Bớt vùng da", "Về vùng tự nhận"; thanh kéo, tìm mụn và file xuất cùng theo vùng này.
- "Khử đỏ" và "Đều màu da" kéo về màu da lành xung quanh, giữ lỗ chân lông, giữ sắc ấm của bóng, không nhuộm vải trắng.
- Tìm mụn: thêm mụn đầu mủ và nốt sưng đỏ.
- Đã click thử "Hiện vùng da" và "Bớt vùng da" ngày 2026-12-24; user đã dùng "Thêm vùng da". "Về vùng tự nhận" đã click trên iPhone ngày 2026-12-25.

**Cập nhật (2026-12-23) — Khử noise, DNG hiện đen (ADR-0037)**

- Nhóm "Khử noise" trong panel Màu: "Noise sáng tối" và "Noise màu"; nhập `.xmp` đọc noise sáng tối. Preset nhập từ trước cần nhập lại.
- DNG nén "lossy" của Lightroom bị macOS dựng ra ảnh đen: app dùng ảnh xem trước trong file và báo ở dưới canvas.
- DNG của Lightroom: canvas, thanh kéo và file xuất cùng dựng từ dữ liệu RAW, không còn nhảy sang ảnh đã chỉnh sẵn khi chạm vào cân bằng trắng (ADR-0038).

**Cập nhật (2026-12-26) — bảng Mask thay cho Cọ mask (ADR-0065)**

- Tự tìm từng người trong ảnh, chọn vùng của họ (cả người, da mặt, da người, tóc, mắt, lông mày, môi, răng, quần áo) hoặc nền, rồi chỉnh sáng và màu riêng cho từng mask; danh sách gom theo người.
- Gộp nhiều mask làm một, thêm hoặc bớt vùng, đảo vùng, sửa bằng cọ; dán sang ảnh khác thì tự tìm lại vùng.
- Trên thanh công cụ, "Mask" đứng chỗ của "Cọ mask". Ảnh cũ có nét Cọ mask vẫn giữ nguyên tác dụng.
- Chưa click thử trên app thật.
- "Xoá vật thể" được user mở lại cùng ngày, xem mục dưới.

**Cập nhật (2026-12-26) — Xoá vật thể (ADR-0066)**

- Công cụ riêng cạnh "Tẩy vết" (phím E), iPhone có ở hàng dưới cùng: khoanh quanh vật thể hoặc bấm vào nó, phần được chọn tô đỏ, bấm "Xoá" (phím ⌫).
- Khoanh trúng chỗ app không nhận ra thì lấy cả vùng khoanh. "Cả vùng" dành cho bóng đổ và vết bẩn, "Bớt ra" để bỏ phần thừa.
- Chạy trên máy, làm từ file gốc nên màn hình và file xuất giống nhau; ảnh RAW đã đổi sáng và màu cũng khớp.
- Từng vật thể trả lại được; hoàn tác được; người đã xoá không bị tính vào da, tóc, mask nữa.
- Chỗ trống lớn nằm trên cây lá thì hơi mờ; bóng đổ phải khoanh riêng; ảnh nhỏ ở thư viện chưa hiện phần đã xoá.
- Chưa click thử trên app thật, chưa đo trên iPhone.

**Cập nhật (2026-12-26) — iPhone xuất vào Photos (ADR-0067), vết đã tẩy không còn viền**

- iPhone: ảnh xuất xong được lưu thẳng vào Photos, nằm ở vị trí mới nhất. File không còn thông tin máy ảnh cũ, giờ chụp là giờ xuất. Mac vẫn xuất ra thư mục và giữ thông tin như trước.
- Xuất lại ảnh không đổi gì thì không bị lưu hai lần. Chưa có quyền Photos thì báo ngay, không xuất.
- "Tẩy vết": vết đã tô không còn viền che kết quả. Giữ ⌥ hoặc ⌘ (iPhone: "Bỏ một vết", "Chọn vết") thì viền mới hiện để chọn.

**Cập nhật (2026-12-26) — vùng da có cả thân người (ADR-0068)**

- Các thanh trượt Da làm luôn cổ, vai, tay, không cần bật "Sửa da" nữa. Muốn chỉ làm mặt thì bật "Chỉ làm da mặt" ở đó.
- Tay áo che trước mặt không còn bị nhận là da.
- Ảnh đã chỉnh da từ trước cũng đổi theo. "Tìm mụn" vẫn chỉ tìm trên mặt.
- Còn sót: ngón tay ló ra khỏi tay áo, phải tô thêm bằng "Thêm vùng da".
