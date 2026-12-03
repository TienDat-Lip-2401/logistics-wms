# Sơ đồ quan hệ dữ liệu (ERD)

16 bảng, 29 khóa ngoại — chia thành 4 sơ đồ cho dễ đọc. Luồng nghiệp vụ xem [business-flows.md](business-flows.md).

| Nhóm | Bảng | File |
|---|---|---|
| Danh mục | Owner, Product, Lot, Warehouse, Zone, Location | `01_master_data.sql` |
| Nhập hàng | InboundOrder, InboundOrderLine, Receipt, ReceiptLine, PutAwayLine | `02_inbound.sql` |
| Xuất hàng | OutboundOrder, OutboundOrderLine, Allocation | `03_outbound.sql` |
| Tồn kho | InventoryBalance, InventoryLedger | `04_inventory.sql` |

Ký hiệu quan hệ: `||--o{` một – nhiều (có thể 0), `||--|{` một – nhiều (ít nhất 1), `||--o|` một – không hoặc một.

---

## 1. Tổng quan

Chỉ tên bảng và quan hệ. Ba nhóm chứng từ (nhập, xuất, tồn kho) đều trỏ về cùng bộ danh mục **Sản phẩm – Lô – Vị trí**.

```mermaid
erDiagram
    Owner ||--o{ Product : "sở hữu"
    Product ||--o{ Lot : "có lô"
    Warehouse ||--o{ Zone : "chia khu"
    Warehouse ||--o{ Location : "có"
    Zone ||--o{ Location : "gồm"

    Owner ||--o{ InboundOrder : "gửi hàng"
    Warehouse ||--o{ InboundOrder : "nhập vào"
    InboundOrder ||--|{ InboundOrderLine : "gồm"
    Product ||--o{ InboundOrderLine : ""
    InboundOrder ||--o| Receipt : "nhận 1 lần"
    Location ||--o{ Receipt : "dỡ tại"
    Receipt ||--|{ ReceiptLine : "gồm"
    InboundOrderLine ||--o{ ReceiptLine : "nhận theo lô"
    Lot ||--o{ ReceiptLine : ""
    ReceiptLine ||--o{ PutAwayLine : "cất lên kệ"
    Location ||--o{ PutAwayLine : "cất vào"

    Owner ||--o{ OutboundOrder : "yêu cầu giao"
    Warehouse ||--o{ OutboundOrder : "xuất từ"
    OutboundOrder ||--|{ OutboundOrderLine : "gồm"
    Product ||--o{ OutboundOrderLine : ""
    OutboundOrderLine ||--o{ Allocation : "phân bổ FEFO"
    Lot ||--o{ Allocation : ""
    Location ||--o{ Allocation : ""

    Product ||--o{ InventoryBalance : ""
    Lot ||--o{ InventoryBalance : ""
    Location ||--o{ InventoryBalance : ""
    Product ||--o{ InventoryLedger : ""
    Lot ||--o{ InventoryLedger : ""
    Location ||--o{ InventoryLedger : ""
```

---

## 2. Danh mục và tồn kho

Tồn kho xác định theo **Chủ hàng + Sản phẩm + Lô + Vị trí**. Hạn dùng là thuộc tính của Lô.

```mermaid
erDiagram
    Owner ||--o{ Product : "sở hữu"
    Product ||--o{ Lot : "có lô"
    Warehouse ||--o{ Zone : "chia khu"
    Warehouse ||--o{ Location : "có"
    Zone ||--o{ Location : "gồm"
    Product ||--o{ InventoryBalance : ""
    Lot ||--o{ InventoryBalance : ""
    Location ||--o{ InventoryBalance : "đang nằm ở"
    Product ||--o{ InventoryLedger : ""
    Lot ||--o{ InventoryLedger : ""
    Location ||--o{ InventoryLedger : "phát sinh tại"

    Owner {
        int OwnerId PK
        varchar OwnerCode UK
        nvarchar OwnerName
    }
    Product {
        int ProductId PK
        int OwnerId FK "UK cùng Sku"
        varchar Sku "trùng được giữa các chủ hàng"
        nvarchar ProductName
        nvarchar Uom "đơn vị tính"
        int ShelfLifeDays "NULL = không hạn dùng"
    }
    Lot {
        int LotId PK
        int ProductId FK "UK cùng LotNo"
        varchar LotNo
        date ManufactureDate
        date ExpiryDate "dùng cho FEFO"
    }
    Warehouse {
        int WarehouseId PK
        varchar WarehouseCode UK
        nvarchar WarehouseName
    }
    Zone {
        int ZoneId PK
        int WarehouseId FK
        varchar ZoneCode "UK trong kho"
    }
    Location {
        int LocationId PK
        int WarehouseId FK
        int ZoneId FK "khu phải thuộc đúng kho"
        varchar LocationCode "UK trong kho, vd A-01-02"
        varchar LocationType "RECEIVING hoặc STORAGE"
    }
    InventoryBalance {
        int BalanceId PK
        int OwnerId FK "UK: Owner+Product+Lot+Location"
        int ProductId FK
        int LotId FK
        int LocationId FK
        int OnHandQty "tồn thực tế, không âm"
        int AllocatedQty "đã giữ, không vượt tồn"
        int AvailableQty "tính ra: OnHand - Allocated"
    }
    InventoryLedger {
        bigint LedgerId PK
        datetime2 TxnAt
        varchar TxnType "RECEIVE, PUTAWAY, PICK..."
        int OwnerId FK
        int ProductId FK
        int LotId FK
        int LocationId FK
        int QtyChange "cộng vào, trừ ra"
        varchar RefType "chứng từ gốc"
        int RefId
        varchar RefNo
    }
```

---

## 3. Nhập hàng

Đơn nhập → Phiếu nhận (đếm thực tế, tách theo lô) → Cất lên kệ.
Trạng thái đơn: `Draft → Confirmed → Received → PutAway` (hoặc `Cancelled`).

```mermaid
erDiagram
    Owner ||--o{ InboundOrder : "gửi hàng"
    Warehouse ||--o{ InboundOrder : "nhập vào"
    InboundOrder ||--|{ InboundOrderLine : "gồm"
    Product ||--o{ InboundOrderLine : ""
    InboundOrder ||--o| Receipt : "nhận 1 lần"
    Location ||--o{ Receipt : "dỡ tại"
    Receipt ||--|{ ReceiptLine : "gồm"
    InboundOrderLine ||--o{ ReceiptLine : "nhận theo lô"
    Lot ||--o{ ReceiptLine : ""
    ReceiptLine ||--o{ PutAwayLine : "cất lên kệ"
    Location ||--o{ PutAwayLine : "cất vào"

    InboundOrder {
        int InboundOrderId PK
        varchar InboundNo UK
        int OwnerId FK
        int WarehouseId FK
        date ExpectedDate
        varchar Status "Draft..PutAway, Cancelled"
    }
    InboundOrderLine {
        int InboundOrderLineId PK
        int InboundOrderId FK
        int OwnerId FK "cùng chủ hàng với đơn"
        int ProductId FK "UK trong đơn"
        int ExpectedQty "số dự kiến"
        int ReceivedQty "số thực nhận"
        int VarianceQty "tính ra: thực nhận - dự kiến"
    }
    Receipt {
        int ReceiptId PK
        varchar ReceiptNo UK
        int InboundOrderId FK "UK: mỗi đơn nhận 1 lần"
        int LocationId FK "vị trí RECEIVING"
        datetime2 ReceivedAt
    }
    ReceiptLine {
        int ReceiptLineId PK
        int ReceiptId FK
        int InboundOrderLineId FK
        int LotId FK
        int Qty
    }
    PutAwayLine {
        int PutAwayLineId PK
        int ReceiptLineId FK
        int ToLocationId FK "vị trí STORAGE"
        int Qty
    }
```

---

## 4. Xuất hàng

Đơn xuất → Phân bổ FEFO (giữ hàng theo lô và vị trí) → Lấy hàng = xác nhận các dòng phân bổ.
Trạng thái đơn: `Draft → Allocated → Picked → Shipped` (hoặc `Cancelled`).

```mermaid
erDiagram
    Owner ||--o{ OutboundOrder : "yêu cầu giao"
    Warehouse ||--o{ OutboundOrder : "xuất từ"
    OutboundOrder ||--|{ OutboundOrderLine : "gồm"
    Product ||--o{ OutboundOrderLine : ""
    OutboundOrderLine ||--o{ Allocation : "phân bổ FEFO"
    Lot ||--o{ Allocation : "lấy từ lô"
    Location ||--o{ Allocation : "lấy tại"

    OutboundOrder {
        int OutboundOrderId PK
        varchar OutboundNo UK
        int OwnerId FK
        int WarehouseId FK
        nvarchar ReceiverName
        varchar ReceiverPhone
        nvarchar DeliveryAddress
        decimal CodAmount "tiền thu hộ"
        varchar Status "Draft..Shipped, Cancelled"
    }
    OutboundOrderLine {
        int OutboundOrderLineId PK
        int OutboundOrderId FK
        int OwnerId FK "cùng chủ hàng với đơn"
        int ProductId FK "UK trong đơn"
        int OrderedQty
    }
    Allocation {
        int AllocationId PK
        int OutboundOrderLineId FK
        int LotId FK
        int LocationId FK "vị trí STORAGE"
        int Qty
        varchar Status "Active, Picked, Released"
    }
```

---

## 5. Ghi chú thiết kế

**Khóa ngoại kép** — dùng 2 cột trong một khóa ngoại để database tự đảm bảo luật nghiệp vụ, kể cả khi sửa dữ liệu trực tiếp:

| Khóa ngoại | Luật được đảm bảo |
|---|---|
| `Location (WarehouseId, ZoneId) → Zone` | Khu vực phải thuộc đúng kho của vị trí |
| `InboundOrderLine (InboundOrderId, OwnerId) → InboundOrder`<br>`InboundOrderLine (OwnerId, ProductId) → Product` | Đơn nhập không chứa sản phẩm của chủ hàng khác |
| `OutboundOrderLine` — tương tự | Đơn xuất không chứa sản phẩm của chủ hàng khác |
| `InventoryBalance`, `InventoryLedger (OwnerId, ProductId) → Product` | Tồn kho và sổ kho đúng chủ hàng |
| `InventoryBalance`, `InventoryLedger (ProductId, LotId) → Lot` | Lô phải thuộc đúng sản phẩm |

**Sổ kho và tồn kho**

- `InventoryLedger` chỉ **thêm dòng**; trigger `trg_InventoryLedger_ReadOnly` chặn mọi UPDATE/DELETE. Ghi sai thì ghi thêm dòng điều chỉnh (`ADJUST`).
- `InventoryBalance` là ảnh chụp tồn hiện tại, được procedure cộng/trừ **trong cùng transaction** với việc ghi sổ.
- Bất biến kiểm thử được: tổng `QtyChange` của một dòng tồn = `OnHandQty`; tổng `Allocation` đang `Active` = `AllocatedQty`.

**Ràng buộc do database chặn**

- Tồn không âm, đã giữ không vượt tồn (`CHECK` trên `InventoryBalance`).
- Mỗi đơn nhập chỉ có một phiếu nhận (`UNIQUE` trên `Receipt.InboundOrderId`).
- Trạng thái chỉ nhận giá trị hợp lệ (`CHECK ... IN (...)`); việc chuyển trạng thái đúng thứ tự do procedure kiểm tra.

**Luật do procedure kiểm tra** (liên quan nhiều bảng hoặc tổng số lượng): loại vị trí `RECEIVING`/`STORAGE`, lô thuộc đúng sản phẩm của dòng đơn, tổng cất lên kệ = số đã nhận, phân bổ đủ số lượng và không lấy lô hết hạn.
