# eShop database entity relationship diagram

Source: `model.xml` inside [eshop.bacpac](./eshop.bacpac). This diagram covers all **7 tables in the `dbo` schema**, including the migration history table, and all **6 declared foreign keys**. It describes the database restored from that BACPAC, not later application migrations.

All entities below belong to `dbo`. SQL types are shown as attribute types; lengths, precision, nullability, and identity columns are noted in descriptions. `PK` means primary key, `FK` means foreign key, and `UK` means a unique index.

## Diagram

<!-- mermaid-checked: every attribute is `<type> <name> [<key>] ["<description>"]` with at most one of PK/FK/UK, no \n in descriptions, no {} in descriptions, every relationship label is double-quoted -->
```mermaid
erDiagram
    User ||--o{ Order : "places"
    Order ||--o{ OrderLine : "contains"
    Product ||--o{ OrderLine : "referenced by"
    Store ||--o{ OrderLine : "fulfills"
    Store ||--o{ StoreProduct : "has"
    Product ||--o{ StoreProduct : "available through"

    User {
        int Id PK "NOT NULL; IDENTITY"
        nvarchar UserName UK "50; NOT NULL"
        nvarchar Email "100; NOT NULL"
        nvarchar PasswordHash "80; NOT NULL"
        nvarchar PasswordSalt "24; NOT NULL"
        nvarchar Roles "200; NULL"
        bit IsApproved "NOT NULL"
        datetime CreatedUtc "NOT NULL"
        datetime LastLoginUtc "NULL"
    }

    Order {
        int Id PK "NOT NULL; IDENTITY"
        int UserId FK "NOT NULL"
        datetime PlacedUtc "NOT NULL"
        money Total "NOT NULL"
    }

    OrderLine {
        int Id PK "NOT NULL; IDENTITY"
        int StoreId FK "NOT NULL"
        int OrderId FK "NOT NULL"
        int ProductId FK "NOT NULL"
        nvarchar ProductName "200; NOT NULL"
        money UnitPrice "NOT NULL"
        int Quantity "NOT NULL"
    }

    Product {
        int Id PK "NOT NULL; IDENTITY"
        nvarchar Name "max; NULL"
        nvarchar Description "max; NULL"
        decimal Price "18,2; NOT NULL"
        nvarchar ImageUrl "max; NULL"
    }

    Store {
        int Id PK "NOT NULL; IDENTITY"
        nvarchar Name "max; NULL"
        nvarchar City "max; NULL"
        nvarchar State "max; NULL"
        nvarchar Hours "max; NULL"
    }

    StoreProduct {
        int StoreId PK "NOT NULL; composite PK; also FK to Store"
        int ProductId PK "NOT NULL; composite PK; also FK to Product"
    }

    __MigrationHistory {
        nvarchar MigrationId PK "150; NOT NULL; composite PK"
        nvarchar ContextKey PK "300; NOT NULL; composite PK"
        varbinary Model "max; NOT NULL"
        nvarchar ProductVersion "32; NOT NULL"
    }
```

## Relationships and delete behavior

Every foreign key column is `NOT NULL`: each child references exactly one parent, while a parent can have zero or more children.

| Parent key | Child foreign key | On parent delete |
|---|---|---|
| `dbo.User.Id` | `dbo.Order.UserId` | NO ACTION |
| `dbo.Order.Id` | `dbo.OrderLine.OrderId` | CASCADE |
| `dbo.Product.Id` | `dbo.OrderLine.ProductId` | NO ACTION |
| `dbo.Store.Id` | `dbo.OrderLine.StoreId` | NO ACTION |
| `dbo.Store.Id` | `dbo.StoreProduct.StoreId` | CASCADE |
| `dbo.Product.Id` | `dbo.StoreProduct.ProductId` | CASCADE |

- `StoreProduct` is the many-to-many junction between stores and products. Its composite primary key is `(StoreId, ProductId)`.
- `__MigrationHistory` stores Entity Framework migration metadata. Its composite primary key is `(MigrationId, ContextKey)`, and it has no declared foreign keys.
- `User.UserName` has a unique index named `IX_UserName`.
- Relationship labels summarize the foreign key links; they do not imply additional database constraints. For example, `OrderLine` references `Store` and `Product` separately, not the composite key in `StoreProduct`.
