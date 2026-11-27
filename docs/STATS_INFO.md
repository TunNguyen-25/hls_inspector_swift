# Các số liệu trên dashboard

Mỗi số liệu dưới đây ghi rõ dữ liệu gốc và cách tính. Dashboard tự gọi API để cập nhật mỗi 2 giây ([dashboard.js:311-334](../Sources/HLSInspector/Dashboard/dashboard.js#L311-L334)).

## Dữ liệu gốc của mỗi request

Swift đo các giá trị sau cho mỗi request:

- **`bytes`**: kích thước body nhận được từ CDN, gán ở [HLSInspector.swift:254](../Sources/HLSInspector/HLSInspector.swift#L254).
  - Không tính header.
  - Là body **sau khi giải nén** (gzip).
  - Với playlist: là bản gốc, trước khi proxy viết lại URL bên trong.
  - Với request range (206): chỉ là phần range được trả về.
- **`wireBytes`**: số byte body thực sự đi trên mạng, tức **trước khi giải nén**, gồm cả framing của giao thức. Lấy từ `countOfResponseBodyBytesReceived` của metrics ([HLSExchange.swift:23](../Sources/HLSInspector/HLSExchange.swift#L23)).
  - Không có khi request chưa xong.
  - Khi CDN không nén, `wireBytes` ≈ `bytes`. Khi có gzip, `wireBytes` có thể nhỏ hơn nhiều lần.
- **`ms`**: thời gian từ ngay trước khi proxy gửi request lên CDN đến khi nhận xong response ([HLSInspector.swift:215-218](../Sources/HLSInspector/HLSInspector.swift#L215-L218)). Không tính đoạn giữa player và proxy.
- **`duration`**: thời lượng segment, lấy từ `#EXTINF` trong media playlist đã tải trước đó ([HLSInspector.swift:272](../Sources/HLSInspector/HLSInspector.swift#L272), [HLSLogger.swift:216-252](../Sources/HLSInspector/HLSLogger.swift#L216-L252)).
  - Segment được ghép với dòng `#EXTINF` theo URL. Nếu playlist dùng `#EXT-X-BYTERANGE`, ghép thêm theo **byte cuối** của range. Nhờ vậy, request mà AVPlayer gộp init segment với segment đầu (ví dụ `bytes=0-1508718`) vẫn khớp được.
  - Chỉ có ở segment.

Proxy không dùng cache (`urlCache = nil`, [HLSInspector.swift:31](../Sources/HLSInspector/HLSInspector.swift#L31)). Mọi request đều đi tới CDN, nên số liệu luôn là số đo trên mạng thật.

Một request được tính là:

- **Lỗi** khi có `error` hoặc `status >= 400` ([HLSStore.swift:29](../Sources/HLSInspector/HLSStore.swift#L29), [dashboard.js:51](../Sources/HLSInspector/Dashboard/dashboard.js#L51)).
  - `error` gồm cả trường hợp đã có status nhưng **mất kết nối giữa chừng** ([HLSInspector.swift:220](../Sources/HLSInspector/HLSInspector.swift#L220)). Khi đó player nhận 502, bảng hiện status (ví dụ `200`) trong ô màu đỏ.
  - Redirect 3xx không tính là lỗi.
- **Xong** khi đã có response hoặc đã có lỗi ([HLSExchange.swift:21](../Sources/HLSInspector/HLSExchange.swift#L21)).

## Card session (cột trái)

| Số liệu | Cách tính |
|---|---|
| Đang phát / Đã dừng | "Đang phát" khi có request trong vòng `max(10s, 3 × target duration)` gần nhất, hoặc còn request đang chạy ([HLSStore.swift:25-28](../Sources/HLSInspector/HLSStore.swift#L25-L28)). Đây chỉ là phỏng đoán: VOD đã buffer xong vẫn hiện "Đã dừng", còn player vừa tắt vẫn hiện "Đang phát" thêm vài chục giây. |
| N request | Số request đang lưu, tối đa 3000. Khi vượt mức, request cũ nhất bị xoá ([HLSStore.swift:54](../Sources/HLSInspector/HLSStore.swift#L54)). |
| N lỗi | Số request lỗi trong số request đang lưu. |

## Dải thống kê

Tính trên tất cả request của session. Bộ lọc không ảnh hưởng tới dải này ([dashboard.js:141-155](../Sources/HLSInspector/Dashboard/dashboard.js#L141-L155)).

| Ô | Công thức |
|---|---|
| Request | Tổng số request, gồm cả request đang chạy. |
| Lỗi | Số request lỗi. |
| Dung lượng | Tổng `wireBytes` (nếu thiếu thì dùng `bytes`) của các request đã xong và không có `error`. Là số byte thực sự đi trên mạng. |
| Thời gian TB | Trung bình `ms` của các request đã xong và không có `error`, làm tròn. |
| Chậm nhất | `ms` lớn nhất trong nhóm request trên. |
| Tải / thời lượng (max) | Giá trị lớn nhất của `ms / 1000 / duration` trên các segment đã biết `duration`. Ô chuyển **đỏ khi ≥ 1**, nghĩa là có segment tải lâu hơn thời gian phát của nó, nên player dễ bị giật. Ô này ẩn nếu chưa ghép được segment nào. |

Request có `error` (lỗi mạng hoặc mất kết nối giữa chừng) và request đang chạy bị loại khỏi các phép tính này. Request 4xx/5xx **vẫn được tính**.

## Bảng request

Code ở [dashboard.js:157-174](../Sources/HLSInspector/Dashboard/dashboard.js#L157-L174).

| Cột | Cách tính |
|---|---|
| Size | `bytes` (body đã giải nén), tính theo cơ số 1024 ([dashboard.js:46-50](../Sources/HLSInspector/Dashboard/dashboard.js#L46-L50)). |
| ms | `ms` của request. |
| Thanh trong ô ms | Độ dài = `ms / ms lớn nhất × 100%`, trong đó "ms lớn nhất" lấy trong các dòng **đang hiển thị** (sau khi lọc) ([dashboard.js:165](../Sources/HLSInspector/Dashboard/dashboard.js#L165)). |

Bộ lọc loại gom các loại request vào từng nút ([dashboard.js:52](../Sources/HLSInspector/Dashboard/dashboard.js#L52)). Loại của mỗi request được xác định ở [HLSLogger.swift:125-133](../Sources/HLSInspector/HLSLogger.swift#L125-L133).

| Nút | Gồm |
|---|---|
| Playlist | `master`, `media playlist`, `playlist` |
| Segment | `segment` (đuôi `.ts`, `.m4s`, `.mp4`, `.aac`, `.vtt`…) |
| Key | `key` (đuôi `.key`) |
| Khác | `file` (mọi đuôi còn lại) |

## Chi tiết một request

### Thanh thời gian

Thanh được tính từ metrics của URLSession, mỗi đoạn làm tròn xuống ms nguyên ([HLSLogger.swift:140-151](../Sources/HLSInspector/HLSLogger.swift#L140-L151), [dashboard.js:208-222](../Sources/HLSInspector/Dashboard/dashboard.js#L208-L222)).

| Đoạn | Cách tính |
|---|---|
| DNS | `domainLookupEnd − domainLookupStart` |
| Kết nối | `(connectEnd − connectStart) − TLS`. Theo tài liệu Apple, `connectEndDate` đã bao gồm handshake TLS, nên phải trừ TLS ra. |
| TLS | `secureConnectionEnd − secureConnectionStart` |
| Chờ phản hồi | `responseStart − requestStart` |
| Tải về | `responseEnd − responseStart` |
| Khác | `Tổng − các đoạn trên`: thời gian chờ kết nối, overhead và sai số làm tròn. Thường chỉ vài ms. |
| Tổng | `ms` của request |

Lưu ý khi đọc thanh:

- Request dùng lại kết nối cũ sẽ không có DNS, Kết nối và TLS.
- Đoạn nào bằng 0 thì bị ẩn.
- Dòng `connect` trong log gốc là số **đã gồm** TLS.

### Ô thông tin

Xem [dashboard.js:245](../Sources/HLSInspector/Dashboard/dashboard.js#L245).

| Ô | Cách tính |
|---|---|
| Kích thước | `bytes`, tính theo cơ số **1000** bằng `ByteCountFormatter` ([HLSLogger.swift:89-94](../Sources/HLSInspector/HLSLogger.swift#L89-L94)). Nếu response bị nén (có `Content-Encoding`), hiện thêm `… on wire` = `wireBytes`. Vì cột Size trong bảng dùng cơ số 1024, hai chỗ có thể lệch nhau, ví dụ 2 291 004 byte hiện `2,3 MB` ở đây nhưng `2.2 MB` trong bảng. |
| Tốc độ | `wireBytes × 8 / thời gian / 1000`, đơn vị Mbps; dùng `bytes` nếu chưa có `wireBytes` ([HLSLogger.swift:158-169](../Sources/HLSInspector/HLSLogger.swift#L158-L169)). `(download)` lấy thời gian là đoạn Tải về, phản ánh tốc độ đường truyền. `(total)` lấy thời gian là Tổng, nên với file nhỏ con số này thấp. |
| Segment | `duration · load ms/1000/duration × · media bytes×8/duration Mbps` ([HLSLogger.swift:97-101](../Sources/HLSInspector/HLSLogger.swift#L97-L101)). `load` dưới 1 nghĩa là segment tải nhanh hơn thời gian phát. `media` là bitrate thực của segment, có thể so với `BANDWIDTH` khai báo trong master. |
| Kết nối | `IP:port · giao thức · reused/new` của lần kết nối cuối ([HLSLogger.swift:171-175](../Sources/HLSInspector/HLSLogger.swift#L171-L175)). |

## Tự kiểm tra

Lệnh dưới đây tính lại dải thống kê của session 1 theo đúng công thức của dashboard. Kết quả phải khớp với dải thống kê trên màn hình.

```sh
curl -s localhost:8765/__inspector/sessions/1 | jq '.records as $r | ($r | map(select(.finished and .error == null))) as $d |
  {requests: ($r|length), failed: ($r|map(select(.error != null or (.status // 0) >= 400))|length),
   MiB: (($d|map(.wireBytes // .bytes)|add) / 1048576), avg_ms: (($d|map(.ms)|add) / ($d|length) | round),
   max_ms: ($d|map(.ms)|max), max_load: ($d|map(select(.duration > 0) | .ms / 1000 / .duration)|max)}'
```
