# Luồng nghiệp vụ

Tài liệu mô tả cách hàng hóa đi qua hệ thống: **nhập kho → lưu kho → xuất kho → vận chuyển**.
Đây là bản thiết kế cho bảng, stored procedure và kiểm thử: mỗi chứng từ là một bảng, mỗi lần chuyển
trạng thái là một procedure, mỗi trường hợp ngoại lệ là một bài kiểm thử.

---

## 1. Khái niệm chung

### 1.1. Vai trò

| Vai trò | Việc làm trong hệ thống |
|---|---|
| **Chủ hàng** (Owner) | Doanh nghiệp gửi hàng vào kho. Tạo đơn nhập, đơn xuất. Hàng của chủ hàng nào chỉ xuất cho chủ hàng đó |
| **Điều phối kho** | Duyệt đơn, phân bổ tồn kho cho đơn xuất |
| **Thủ kho** | Nhận hàng, cất hàng lên kệ, lấy hàng theo phiếu |
| **Điều phối vận tải** | Tạo chuyến xe, gán vận đơn cho xe và tài xế |
| **Tài xế** | Giao hàng, báo kết quả giao, thu tiền COD |

### 1.2. Tồn kho được xác định theo gì

Một dòng tồn kho = **Chủ hàng + Sản phẩm + Vị trí + Lô**. Hạn sử dụng là thuộc tính của lô.

> Ví dụ: *Chủ hàng A — Sữa hộp 180ml — Kệ A-01-02 — Lô L240115 (HSD 15/01/2027)*: 60 hộp.

### 1.3. Ba con số tồn kho

| Con số | Ý nghĩa | Thay đổi khi |
|---|---|---|
| **Tồn thực tế** (OnHand) | Số hàng đang thật sự nằm ở vị trí đó | Nhận hàng, cất hàng, lấy hàng, hoàn hàng |
| **Đã giữ** (Allocated) | Số hàng đã phân bổ cho đơn xuất nhưng chưa lấy | Phân bổ, lấy hàng, hủy đơn |
| **Khả dụng** (Available) | `Tồn thực tế − Đã giữ`. **Đơn xuất mới chỉ được lấy từ số này** | Tính ra, không lưu |

### 1.4. Loại vị trí

| Loại | Dùng cho | Được phân bổ cho đơn xuất? |
|---|---|---|
| `RECEIVING` | Khu nhận hàng: hàng vừa nhận, chưa cất lên kệ | Không |
| `STORAGE` | Kệ lưu trữ | **Có** |

Hàng chỉ bán được (phân bổ được) khi đã cất lên kệ `STORAGE`.

### 1.5. Quy tắc bất biến

Các quy tắc luôn phải đúng, ở mọi thời điểm. Mỗi quy tắc có ít nhất một bài kiểm thử.

1. Tồn thực tế không bao giờ âm.
2. Đã giữ không bao giờ lớn hơn tồn thực tế (khả dụng ≥ 0).
3. **Không sửa trực tiếp số tồn kho.** Mọi thay đổi tồn thực tế đều sinh **một dòng sổ kho** ghi rõ chứng từ gốc.
4. Tổng các dòng sổ kho của một dòng tồn = tồn thực tế của dòng đó.
5. Chứng từ chỉ chuyển trạng thái theo đúng sơ đồ bên dưới; chuyển sai bị từ chối.
6. Không bao giờ xóa chứng từ; hủy là chuyển sang trạng thái `Cancelled`.

---

## 2. Luồng nhập hàng (Inbound)

### 2.1. Các bước

| # | Ai | Việc | Chứng từ | Tồn kho |
|---|---|---|---|---|
| 1 | Chủ hàng | Báo sắp gửi hàng: sản phẩm, số lượng dự kiến, ngày dự kiến | Đơn nhập (`Draft`) | Không đổi |
| 2 | Điều phối kho | Duyệt đơn | Đơn nhập → `Confirmed` | Không đổi |
| 3 | Thủ kho | Đếm hàng thực tế khi xe tới, ghi **lô và hạn dùng** từng dòng | Phiếu nhận hàng; đơn nhập → `Received` | **+ Tồn thực tế** ở vị trí `RECEIVING`; ghi sổ kho `RECEIVE` |
| 4 | Thủ kho | Cất hàng lên kệ, **có thể chia nhiều đợt**, một lô chia được ra nhiều ô | Dòng cất hàng; đơn nhập → `PutAway` khi đã cất hết | **− RECEIVING, + STORAGE**; ghi 2 dòng sổ kho `PUTAWAY` |

Một dòng đơn nhập có thể được nhận thành **nhiều lô** (cùng sản phẩm, khác hạn dùng).

### 2.2. Trạng thái đơn nhập

```mermaid
stateDiagram-v2
    [*] --> Draft : sp_CreateInboundOrder
    Draft --> Confirmed : duyệt
    Confirmed --> Received : sp_ReceiveGoods
    Received --> PutAway : sp_PutAway
    Draft --> Cancelled : hủy
    Confirmed --> Cancelled : hủy
    PutAway --> [*]
    Cancelled --> [*]
```

| Trạng thái | Ý nghĩa |
|---|---|
| `Draft` | Mới tạo, còn sửa được |
| `Confirmed` | Đã duyệt, chờ hàng tới |
| `Received` | Đã nhận hàng, đang ở khu nhận hàng |
| `PutAway` | Đã cất hết lên kệ — hoàn tất |
| `Cancelled` | Đã hủy (chỉ khi chưa nhận hàng) |

### 2.3. Ngoại lệ: nhận thiếu hoặc thừa

- Thủ kho ghi **số thực nhận**, không phải số trên đơn. Tồn kho tăng theo số thực nhận.
- Hệ thống lưu **chênh lệch** = thực nhận − dự kiến cho từng dòng.
- Đơn chuyển `Received` ngay, **không nhận thêm lần nữa**. Hàng giao bù (nếu có) đi theo một đơn nhập mới.

> Ví dụ: đơn dự kiến 100 hộp, thực nhận 96 → tồn +96, chênh lệch −4.

---

## 3. Luồng xuất hàng (Outbound)

### 3.1. Các bước

| # | Ai | Việc | Chứng từ | Tồn kho |
|---|---|---|---|---|
| 1 | Chủ hàng | Yêu cầu giao hàng: sản phẩm, số lượng, người nhận, địa chỉ, ngày giao dự kiến, **tiền COD** (nếu có) | Đơn xuất (`Draft`) | Không đổi |
| 2 | Điều phối kho | **Phân bổ theo FEFO** | Dòng phân bổ (lô, vị trí, số lượng); đơn → `Allocated` | **+ Đã giữ** (khả dụng giảm) |
| 3 | Thủ kho | Lấy hàng đúng lô, đúng vị trí theo dòng phân bổ | Phiếu lấy hàng; đơn → `Picked` | **− Tồn thực tế, − Đã giữ**; ghi sổ kho `PICK` |
| 4 | Điều phối vận tải | Bàn giao hàng cho bộ phận vận chuyển | Vận đơn (`Created`); đơn → `Shipped` | Không đổi |

### 3.2. Quy tắc phân bổ FEFO

FEFO = *First Expired, First Out* — lô hết hạn trước xuất trước.

1. Chỉ lấy từ vị trí `STORAGE`, đúng chủ hàng của đơn.
2. Bỏ qua lô **đã hết hạn**.
3. Sắp xếp: **hạn dùng sớm nhất** → nhận vào kho sớm nhất → mã vị trí.
4. Lấy dần theo thứ tự trên cho tới khi đủ số lượng; một dòng đơn có thể được phân bổ từ **nhiều lô, nhiều vị trí**.
5. Toàn bộ đơn được phân bổ trong **một transaction**, khóa các dòng tồn kho đang đọc để hai đơn chạy cùng lúc không giành cùng một lô.

> Ví dụ: đơn cần 100 hộp. Kho có lô L1 (HSD 01/2027) 60 hộp, lô L2 (HSD 03/2027) 80 hộp.
> → Phân bổ L1: 60, L2: 40. Khả dụng còn L1: 0, L2: 40.

### 3.3. Trạng thái đơn xuất

```mermaid
stateDiagram-v2
    [*] --> Draft : sp_CreateOutboundOrder
    Draft --> Allocated : sp_AllocateStock
    Allocated --> Picked : sp_ConfirmPick
    Picked --> Shipped : bàn giao vận chuyển
    Draft --> Cancelled : sp_CancelOutboundOrder
    Allocated --> Cancelled : sp_CancelOutboundOrder (giải phóng hàng đã giữ)
    Shipped --> [*]
    Cancelled --> [*]
```

| Trạng thái | Ý nghĩa |
|---|---|
| `Draft` | Mới tạo, chưa giữ hàng |
| `Allocated` | Đã giữ đủ hàng, chờ thủ kho lấy |
| `Picked` | Đã lấy hàng ra khỏi kệ |
| `Shipped` | Đã bàn giao cho vận chuyển — kho hoàn tất |
| `Cancelled` | Đã hủy (chỉ khi chưa lấy hàng) |

### 3.4. Ngoại lệ

**Không đủ hàng khả dụng khi phân bổ** — từ chối cả đơn:
- Nếu **bất kỳ dòng nào** không đủ khả dụng, **không phân bổ dòng nào**; đơn giữ nguyên `Draft`.
- Thông báo lỗi nêu rõ sản phẩm thiếu, cần bao nhiêu, khả dụng bao nhiêu.

> Ví dụ: cần 100, khả dụng 70 → lỗi *"Sữa hộp 180ml: cần 100, khả dụng 70"*. Không dòng nào bị giữ.

**Hủy đơn đã phân bổ** — giải phóng hàng đã giữ:
- Xóa phần đã giữ theo đúng từng dòng phân bổ (lô, vị trí, số lượng); khả dụng tăng lại đúng bằng số đó.
- Tồn thực tế không đổi, không ghi sổ kho (hàng chưa rời kệ).
- Đơn đã `Picked` trở đi **không hủy được**.

---

## 4. Luồng vận chuyển (Transport)

### 4.1. Các bước

| # | Ai | Việc | Chứng từ |
|---|---|---|---|
| 1 | Hệ thống | Tạo vận đơn khi đơn xuất bàn giao | Vận đơn (`Created`) |
| 2 | Điều phối vận tải | Tạo chuyến: chọn xe, tài xế, ngày chạy; gán các vận đơn vào chuyến | Chuyến xe (`Planned`); vận đơn → `Assigned` |
| 3 | Tài xế | Nhận hàng, xuất phát | Chuyến → `InProgress`; vận đơn → `OutForDelivery` |
| 4a | Tài xế | Giao thành công, thu COD | Vận đơn → `Delivered`; ghi thời điểm giao, số tiền COD đã thu |
| 4b | Tài xế | Giao thất bại, ghi lý do | Vận đơn → `DeliveryFailed`; số lần giao +1 |
| 5 | Điều phối vận tải | Kết thúc chuyến khi mọi vận đơn trong chuyến đã có kết quả | Chuyến → `Completed` |

Mọi lần đổi trạng thái vận đơn đều được ghi vào **lịch sử trạng thái** (thời điểm, người cập nhật, ghi chú) — dùng cho tra cứu hành trình và báo cáo giao đúng hạn.

### 4.2. Trạng thái vận đơn

```mermaid
stateDiagram-v2
    [*] --> Created
    Created --> Assigned : sp_CreateTrip
    Assigned --> OutForDelivery : chuyến xuất phát
    OutForDelivery --> Delivered : sp_ConfirmDelivery (thành công)
    OutForDelivery --> DeliveryFailed : sp_ConfirmDelivery (thất bại)
    DeliveryFailed --> Assigned : giao lại (chưa đủ 3 lần)
    DeliveryFailed --> Returning : lần giao thứ 3 thất bại
    Returning --> Returned : kho nhận lại hàng
    Delivered --> [*]
    Returned --> [*]
```

| Trạng thái | Ý nghĩa |
|---|---|
| `Created` | Chờ xếp chuyến |
| `Assigned` | Đã xếp vào chuyến, chờ xe chạy |
| `OutForDelivery` | Tài xế đang đi giao |
| `Delivered` | Giao thành công — hoàn tất |
| `DeliveryFailed` | Giao thất bại, chờ quyết định giao lại hoặc hoàn |
| `Returning` | Đang chở hàng về kho |
| `Returned` | Kho đã nhận lại hàng — hoàn tất |

### 4.3. Ngoại lệ: giao thất bại

- Tối đa **3 lần giao** (lần đầu + 2 lần giao lại).
- Lần 1, 2 thất bại → vận đơn được xếp vào một chuyến khác để giao lại.
- Lần 3 thất bại → chuyển `Returning`, không cho giao thêm.
- Khi hàng về tới kho: thủ kho nhận lại như **nhận hàng hoàn** — hàng vào vị trí `RECEIVING`, ghi sổ kho `RETURN` (đúng lô cũ), sau đó cất lên kệ như luồng nhập. Vận đơn → `Returned`.

### 4.4. COD

- Tiền COD được ghi khi giao thành công: số phải thu, số thực thu.
- Đối soát tiền tài xế nộp về và trả lại cho chủ hàng thuộc Giai đoạn 5 (`sp_ReconcileCOD`).

---

## 5. Toàn cảnh

```mermaid
flowchart LR
    A[Đơn nhập] -->|nhận hàng| R[(RECEIVING)]
    R -->|cất hàng| S[(STORAGE)]
    S -->|phân bổ FEFO: giữ hàng| B[Đơn xuất]
    B -->|lấy hàng| P[Hàng đã lấy]
    P -->|bàn giao| V[Vận đơn]
    V -->|giao thành công| D[Đã giao + COD]
    V -->|thất bại lần 3| H[Hoàn hàng]
    H -->|nhận hàng hoàn| R
```

## 6. Sổ kho: các loại phát sinh

| Mã | Phát sinh khi | Tồn thực tế |
|---|---|---|
| `RECEIVE` | Nhận hàng vào `RECEIVING` | + |
| `PUTAWAY` | Cất hàng: 1 dòng trừ ở `RECEIVING`, 1 dòng cộng ở `STORAGE` | − / + |
| `PICK` | Lấy hàng cho đơn xuất | − |
| `RETURN` | Nhận lại hàng hoàn vào `RECEIVING` | + |

Điều chuyển (`TRANSFER`) và kiểm kê (`ADJUST`) bổ sung ở Giai đoạn 5.

## 7. Procedure ↔ bước nghiệp vụ

| Procedure | Bước | Kiểm tra trạng thái trước khi chạy |
|---|---|---|
| `sp_CreateInboundOrder` | Tạo đơn nhập | — |
| `sp_ReceiveGoods` | Nhận hàng (cả hàng hoàn) | Đơn nhập `Confirmed` / vận đơn `Returning` |
| `sp_PutAway` | Cất hàng lên kệ | Đơn nhập `Received` |
| `sp_CreateOutboundOrder` | Tạo đơn xuất | — |
| `sp_AllocateStock` | Phân bổ FEFO | Đơn xuất `Draft` |
| `sp_ConfirmPick` | Lấy hàng | Đơn xuất `Allocated` |
| `sp_CancelOutboundOrder` | Hủy đơn xuất, giải phóng hàng giữ | Đơn xuất `Draft` hoặc `Allocated` |
| `sp_CreateTrip` | Tạo chuyến, gán vận đơn | Vận đơn `Created` hoặc `DeliveryFailed` (lần giao < 3) |
| `sp_UpdateShipmentStatus` | Đổi trạng thái vận đơn theo sơ đồ | Theo sơ đồ 4.2 |
| `sp_ConfirmDelivery` | Ghi kết quả giao, COD | Vận đơn `OutForDelivery` |

## 8. Kiểm thử suy ra từ tài liệu

| Bài kiểm thử | Quy tắc / ngoại lệ |
|---|---|
| Nhận 96/100 → tồn +96, chênh lệch −4, không nhận thêm được | 2.3 |
| Phân bổ lấy lô hết hạn sớm trước, bỏ lô đã hết hạn | 3.2 |
| Hai phiên phân bổ cùng lúc không giành cùng một lô, không làm khả dụng âm | 3.2, bất biến 2 |
| Thiếu một dòng → cả đơn không được phân bổ | 3.4 |
| Hủy đơn đã phân bổ → khả dụng tăng lại đúng số đã giữ | 3.4 |
| Lấy hàng khi đơn còn `Draft` → bị từ chối | Bất biến 5 |
| Lần giao thứ 3 thất bại → `Returning`, không xếp chuyến được nữa | 4.3 |
| Tổng sổ kho = tồn thực tế cho mọi dòng tồn | Bất biến 4 |

## 9. Ngoài phạm vi (chưa làm)

- Hàng hỏng, hàng kém chất lượng khi nhận.
- Hủy hoặc trả lại đơn sau khi đã lấy hàng.
- Phân bổ một phần, xuất bù phần thiếu.
- Gộp nhiều đơn vào một lần lấy hàng (wave picking).
- Sức chứa ô kệ (số pallet, tải trọng) và quy tắc không trộn SKU trong một ô.
- Hạn dùng tối thiểu còn lại khi xuất (ví dụ siêu thị chỉ nhận hàng còn ≥ 30 ngày): hiện chỉ loại lô đã hết hạn.
