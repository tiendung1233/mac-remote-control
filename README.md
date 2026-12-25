# MacRemote

**English summary.** MacRemote lets a MacBook's keyboard, mouse and trackpad (including real multi-finger gestures) control a Mac mini, over Tailscale or, when the two are close, over Bluetooth. It also syncs the clipboard, switches at the screen edge, wakes the mini and can unlock it with the MacBook's Touch ID. You build and sign it yourself; the docs and the interface are in Vietnamese. It is a personal project that uses private macOS APIs, and its Bluetooth encryption is self-written and has had no independent security review. See [Giới hạn đã biết](#giới-hạn-đã-biết).

Dùng bàn phím, chuột và trackpad của MacBook để điều khiển Mac mini. Hai máy nối qua Tailscale, không cần chung mạng. Ở gần thì đi được cả bằng Bluetooth. Có copy dán hai chiều, chuyển máy bằng mép màn hình, đánh thức và mở khoá Mac mini bằng Touch ID của MacBook.

- `MacRemote.app`: chạy trên MacBook, có biểu tượng trên thanh menu.
- `MacRemoteAgent.app`: chạy ngầm trên Mac mini, tự bật khi đăng nhập.

## Cần có

- Hai máy Mac chạy macOS 14 trở lên. Mới thử trên một MacBook (macOS 26) và một Mac mini (macOS 27).
- [Tailscale](https://tailscale.com) trên cả hai máy, cùng một tài khoản.
- Từ MacBook vào được Mac mini bằng SSH (bật **Remote Login** trên Mac mini). SSH chỉ dùng để cài và gỡ.
- Xcode hoặc Command Line Tools có Swift 5.9 trở lên, trên MacBook.
- Chứng chỉ ký **Developer ID Application**. Dùng chứng chỉ khác thì đặt `SIGN_IDENTITY`. Chữ ký phải giữ nguyên giữa các lần build, nếu không macOS bắt cấp quyền lại.
- Touch ID trên MacBook, nếu muốn mở khoá bằng vân tay.

## Cài đặt

Chạy trên MacBook. Script cài lên cả hai máy, không dùng `sudo`.

```bash
cp scripts/local.env.example scripts/local.env   # điền IP Tailscale của hai máy và tên SSH
scripts/build.sh      # build và ký, ra thư mục dist/
scripts/install.sh    # cài lên MacBook và Mac mini; build lại rồi chạy lại để cập nhật
```

`scripts/local.env` chứa địa chỉ riêng của bạn và không vào git.

**Khoá chung.** Lần cài đầu, `install.sh` tạo 256 bit ngẫu nhiên bằng `openssl rand` và ghi vào `~/Library/Application Support/MacRemote/secret.key` trên MacBook (chỉ tài khoản của bạn đọc được), rồi chép sang Mac mini qua SSH. Khoá không hiện ra màn hình và không vào git. Đừng gửi tệp này cho ai.

## Cấp quyền (làm một lần, phải bấm tay)

Trên **từng máy**:

1. Mở **System Settings → Privacy & Security → Accessibility** (Cài đặt hệ thống → Quyền riêng tư & Bảo mật → Trợ năng).
2. Bật công tắc của **MacRemote** (MacBook) hoặc **MacRemoteAgent** (Mac mini), rồi nhập mật khẩu máy đó.
3. Nếu không thấy tên: bấm **+**, nhấn ⌘⇧G, gõ `~/Applications`, chọn app.

Cả hai máy cũng hỏi quyền **Bluetooth** (để đo khoảng cách và làm đường truyền): bấm **Cho phép**.

Không cần khởi động lại app. Biểu tượng trên thanh menu: tam giác là chưa sẵn sàng, laptop là đang ở MacBook, Mac mini là đang điều khiển Mac mini.
Nếu macOS hỏi thêm **Input Monitoring** cho MacRemote thì cũng bật.

## Sử dụng

| Việc | Cách làm |
|---|---|
| Chuyển qua lại | ⌃⌥M (Control + Option + M) |
| Thoát khẩn cấp về MacBook | ⌃⌥⌘Esc |
| Chuyển bằng mép màn hình | Đẩy chuột vào mép trên MacBook thêm một chút (khoảng 0,12 giây). Quay về: đẩy vào mép dưới Mac mini |
| Chọn mép, lực đẩy | Menu → "Đẩy chuột để chuyển máy" và "Lực đẩy vào mép". Mép quay về luôn là mép đối diện |
| Chỉ bật mép khi ở gần | Menu → "Chỉ chuyển bằng mép khi ở gần". Chỉnh: đứng ở chỗ 2 m, bấm "Đặt khoảng cách tại đây" |
| Tắt màn hình Mac mini | Menu → "Tắt màn hình Mac mini". Chỉ tắt màn hình, máy vẫn chạy (macOS có thể khoá màn hình theo cài đặt) |
| Đánh thức Mac mini | Menu → "Đánh thức Mac mini", hoặc cứ chuyển sang: "Tự đánh thức khi chuyển sang Mac mini" bật sẵn |
| Copy máy này, dán máy kia | Tự động hai chiều, không cần chuyển máy: chữ, chữ có định dạng, ảnh (tối đa 50 MB). Chưa hỗ trợ file. Tắt được trong menu. Mật khẩu do trình quản lý mật khẩu đánh dấu thì không gửi |
| Tự mở cùng máy | Menu → "Mở khi đăng nhập" |

App tự trả quyền về MacBook khi màn hình Mac mini tắt, khoá hoặc chạy màn hình chờ, khi mất mạng quá 2 giây, MacBook ngủ/khoá, hoặc có ô mật khẩu đang mở trên MacBook.

Không chuyển bằng mép khi đang giữ nút chuột, ở góc màn hình, khi trượt dọc theo mép, hoặc trong 0,3 giây sau lần chuyển trước.

## Tắt và đánh thức

- Màn hình tắt: agent bật lại qua kết nối đang có, dùng được ở mọi mạng. Lúc màn hình đang tắt, mép cần đẩy mạnh hơn để tránh nhầm.
  Màn hình bật lên mà đang khoá thì vẫn sang được để gõ mật khẩu.
- Máy ngủ thật: MacBook gửi gói Wake-on-LAN 3 giây một lần, tối đa 1 phút, tới địa chỉ mạng mà agent đã báo trước đó. Chỉ được khi hai máy
  cùng mạng LAN, và MacRemote được phép dùng **Mạng cục bộ** (macOS hỏi một lần). Mac mini cần bật "Wake for network access".

## Mở khoá Mac mini bằng Touch ID của MacBook

1. Menu → "Lưu mật khẩu Mac mini…", nhập mật khẩu đăng nhập Mac mini hai lần (làm một lần).
2. Khi Mac mini đang khoá: menu → "Mở khoá Mac mini (Touch ID)", đặt ngón tay. App bật màn hình, gõ mật khẩu, bấm Return đúng một lần.

- Không cần mở menu: chuyển sang (mép hoặc ⌃⌥M) lúc Mac mini đang khoá thì MacBook hỏi Touch ID ngay, mở xong thì sang luôn. Trong lúc hỏi,
  chuột và phím vẫn ở MacBook. Bấm Huỷ, sai vân tay hoặc bấm ⌃⌥M lần nữa thì sang để tự gõ mật khẩu; 10 giây sau đó app không hỏi lại.
  Không ai trả lời sau 30 giây thì hộp hỏi tự đóng và chuột ở lại MacBook. Tắt bằng "Tự hỏi Touch ID khi chuyển sang máy đang khoá".
- Chỉ chạy khi đang nối qua **Mạng**. Mật khẩu không bao giờ đi qua Bluetooth.
- Agent chỉ gõ khi màn hình thật sự khoá và ô mật khẩu đang trống, và gửi phím thẳng tới `loginwindow` chứ không tới app khác. Thiếu ký tự
  thì xoá đi và không bấm Return. Không mở được thì báo, không tự thử lại.
- Mật khẩu được mã hoá bằng khoá nằm trong Secure Enclave của MacBook, chip chỉ cho dùng khi khớp vân tay đã có lúc lưu; thêm hay xoá vân tay
  thì phải lưu lại. Bản mã nằm trong Keychain của MacBook, máy khác không giải mã được. Mac mini không lưu gì.
- Khi gửi, mật khẩu được mã hoá thêm một lớp cho khoá dùng một lần của Mac mini, nằm trong kết nối TLS.
- Không chống được phần mềm độc chạy bằng tài khoản của bạn trên một trong hai máy, xem [Giới hạn đã biết](#giới-hạn-đã-biết). Bộ nhớ được xoá sau khi dùng, nhưng macOS có thể còn bản sao tạm mà app không với tới.

## Khoảng cách

App giữ một kết nối Bluetooth nhỏ và đọc độ mạnh của sóng 2 lần mỗi giây. Gần khi mạnh hơn mức đã đặt trừ 3 dB, xa khi yếu hơn mức đó
trừ 9 dB trong 3 giây, hoặc mất tín hiệu 12 giây. Đi xa khi đang điều khiển thì chuột tự về MacBook. ⌃⌥M dùng được ở mọi khoảng cách.

Sóng Bluetooth không đo được mét chính xác: người đứng chắn, bàn, tường làm số nhảy. Coi "2 m" là khoảng 1 đến 4 m.
Bluetooth chỉ để đoán gần/xa, không thay cho khoá xác thực.

## Đường truyền: Mạng và Bluetooth

Menu có hai công tắc riêng, đổi là có hiệu lực ngay và được nhớ:

| Mạng | Bluetooth | Cách chạy |
|---|---|---|
| Bật | Bật | Mặc định. Ưu tiên mạng, mất mạng thì sang Bluetooth, có mạng lại thì về mạng |
| Bật | Tắt | Chỉ đi mạng. Mất mạng thì chuột về MacBook |
| Tắt | Bật | Luôn đi Bluetooth, app không mở kết nối mạng tới Mac mini |
| Tắt | Tắt | Ngắt hẳn. Mép màn hình, ⌃⌥M và "Đánh thức Mac mini" không dùng được |

Khi bật cả hai: mạng ngừng trả lời khoảng 0,8 giây lúc đang điều khiển thì app nhả mọi phím đang giữ rồi sang Bluetooth; mạng ổn định lại
khoảng 2 giây và không giữ phím hay nút nào thì về mạng. Không cần ghép đôi hai máy.

- Hai công tắc này nằm ở MacBook. Agent luôn chờ sẵn trên cả hai đường, vì nếu nó tắt Bluetooth thì lúc mất mạng không có cách nào bật lại.
- Tắt đường Bluetooth không ảnh hưởng việc đo gần/xa. Tắt Bluetooth của macOS thì mất cả hai.
- Đánh thức khi máy ngủ thật luôn gửi gói qua mạng LAN, kể cả khi chỉ bật Bluetooth. Bật lại màn hình thì đi theo đường đang nối.
- Chuột, phím, cuộn, vuốt 3 ngón đều đi được. Khứ hồi thường 55-85 ms (mạng: 2-3 ms), lúc sóng xấu có thể 200-300 ms.
- Di chuyển chuột, cuộn và phần giữa của cú vuốt được gộp lại khi sóng chậm. Phím, nút, điểm đầu và cuối cử chỉ không bị gộp hay bỏ.
- Copy qua Bluetooth chỉ gửi nội dung tới 64 KB.
- Bật Bluetooth xong có thể mất khoảng 3 đến 15 giây mới nối được (menu ghi "Bluetooth: đã nối").

## Cử chỉ

| Cử chỉ | Cách hoạt động |
|---|---|
| Vuốt 3/4 ngón trái, phải (đổi Space) | Cử chỉ thật, chạy theo ngón tay. macOS 27 mất gần 1 giây mới đổi xong sau khi nhả ngón. Menu "Đổi Space nhanh trên Mac mini" rút ngắn nhưng kém mượt, mặc định tắt |
| Vuốt 3/4 ngón lên (Mission Control) | Cử chỉ thật |
| Vuốt 3/4 ngón xuống (App Exposé) | Map sang ⌃↓, vì Dock trên Mac mini mặc định tắt cử chỉ này. Nếu bật nó thì app tự dùng cử chỉ thật |
| Chụm/xoè 4 ngón (Launchpad/Apps, màn hình nền) | Gửi cử chỉ thật |
| Cuộn 2 ngón có quán tính, pinch zoom, xoay | Sự kiện thật |

Dock trên macOS 27 bỏ qua cử chỉ giả nếu thiếu `IOHIDEvent` đi kèm. App gửi nguyên sự kiện của trackpad (đã gồm phần đó) và chỉ
đổi mốc thời gian. Đây là API riêng của Apple, có thể hỏng khi nâng cấp macOS; khi đó bật
"Đổi vuốt 3 ngón thành phím tắt (dự phòng)" trong menu.

## Tắt, bật, gỡ

```bash
# Gỡ khỏi cả hai máy: app, cài đặt, khoá chung, mật khẩu đã lưu
scripts/uninstall.sh

# Mac mini: tắt / bật agent (thay io.github.macremote nếu bạn đã đổi BUNDLE_ID)
ssh macmini 'launchctl bootout gui/$(id -u)/io.github.macremote.agent'
ssh macmini 'launchctl bootstrap gui/$(id -u) ~/Library/LaunchAgents/io.github.macremote.agent.plist'
# Nhật ký (không ghi phím bấm)
ssh macmini 'tail ~/Library/Logs/MacRemoteAgent.log'
```

MacBook: tắt bằng menu → "Tắt MacRemote", mở lại từ `~/Applications/MacRemote.app`.

## Bảo mật

- Agent chỉ nghe trên IP Tailscale của Mac mini (cổng 47800) và chỉ nhận kết nối từ IP Tailscale của MacBook.
- Kết nối mã hoá TLS 1.2 với khoá chung 256-bit; sai khoá thì không bắt tay được.
- Đường Bluetooth không tin vào việc ở gần hay ghép đôi: hai máy chứng minh cho nhau là có `secret.key`, rồi mã hoá bằng khoá tạm
  mới cho mỗi lần nối (X25519, ChaCha20-Poly1305). Gói bị sửa, lặp lại hoặc sai thứ tự thì ngắt kết nối. Máy lạ chỉ thấy một mã Bluetooth
  không có tên và bị ngắt sau 5 giây.
- Ai đọc được `secret.key` và vào được Tailscale của MacBook, hoặc đứng trong tầm Bluetooth, thì điều khiển được Mac mini. Đổi khoá: xoá `secret.key` trên MacBook, chạy lại `install.sh`.

## Giới hạn đã biết

- **Lớp mã hoá Bluetooth do dự án tự viết** (trên các hàm có sẵn của CryptoKit) và **chưa được chuyên gia độc lập nào kiểm tra**. Không yên tâm thì tắt công tắc Bluetooth trong menu MacBook và chỉ đi mạng. Agent vẫn chờ kết nối Bluetooth, nhưng ai nối vào cũng phải có `secret.key`.
- Kết nối mạng dùng TLS với khoá chung và không có forward secrecy: ai ghi lại lưu lượng rồi sau này lấy được `secret.key` thì đọc lại được phím đã gõ. Lưu lượng này còn nằm trong lớp mã hoá của Tailscale.
- Người lạ ở gần có thể phá sóng hoặc chiếm chỗ đường Bluetooth, làm nó không nối được, nhưng không điều khiển được máy.
- **App không chống được phần mềm độc chạy bằng tài khoản của bạn** trên MacBook hoặc Mac mini, kể cả khi nó không có quyền gì đặc biệt:
  - Nó đọc được `secret.key` và sửa được cấu hình, nên có thể đóng giả Mac mini rồi nhận mật khẩu ở lần bạn đặt vân tay tiếp theo.
    Không chấp nhận được rủi ro này thì đừng lưu mật khẩu; các phần khác vẫn dùng bình thường.
  - Trên Mac mini, nó có thể mượn quyền Trợ năng của agent để gõ phím và bấm chuột vào app khác.
- Cử chỉ trackpad và vài phần khác dùng API riêng của Apple, có thể hỏng khi nâng cấp macOS.
- Một MacBook điều khiển một Mac mini. Chưa copy được file.

## Phát triển

`swift test` chạy test giao thức, phím và bắt tay TLS. `MacRemote --bench` gửi lệnh thử từ stdin sang Mac mini và đo độ trễ (xem `Bench.swift`).

## Giấy phép

[MIT](LICENSE). Dự án không dùng thư viện hay tài nguyên của bên thứ ba.
