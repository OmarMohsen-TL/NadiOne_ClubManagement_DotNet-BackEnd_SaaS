/* =====================================================================
   NadiOne – Tenant Data Database (نفس المخطط لكل الأنماط: Shared / Separate / Dedicated)
   الإصدار 1.0 – 9 ديسمبر 2026 – SQL Server 2022 / Azure SQL
   القاعدة: كل جدول تابع لجهة مفتاحه الأساسي (TenantId, Id)، ولا IDENTITY ولا SEQUENCE
   للمفاتيح أو الأرقام التجارية، حتى تنتقل أي جهة أو فروع منها دون تعارض.
   ===================================================================== */
SET NOCOUNT ON;
SET QUOTED_IDENTIFIER ON;
SET ANSI_NULLS ON;
GO
CREATE SCHEMA sec;
GO
CREATE SCHEMA core;
GO
CREATE SCHEMA ref;
GO
CREATE SCHEMA [identity];
GO
CREATE SCHEMA org;
GO
CREATE SCHEMA membership;
GO
CREATE SCHEMA sales;
GO
CREATE SCHEMA access;
GO
CREATE SCHEMA audit;
GO
CREATE SCHEMA infra;
GO

/* ---------- أدوار قاعدة البيانات ---------- */
CREATE ROLE nadione_app;          -- التطبيق: يخضع لـ RLS دائماً
CREATE ROLE nadione_reporting;    -- قراءة فقط وتخضع لـ RLS
CREATE ROLE nadione_tenant_mover; -- أداة النقل والتطهير فقط: تتجاوز RLS
GO

/* ---------- 1) دالة العزل (RLS) ---------- */
CREATE FUNCTION sec.fn_TenantAccess(@TenantId uniqueidentifier)
RETURNS TABLE
WITH SCHEMABINDING
AS
RETURN
    SELECT 1 AS AccessResult
    WHERE @TenantId = CAST(SESSION_CONTEXT(N'TenantId') AS uniqueidentifier)
       OR IS_ROLEMEMBER(N'nadione_tenant_mover') = 1;
GO

/* ---------- 2) البيانات المرجعية المكررة في كل قاعدة (بلا TenantId) ---------- */
CREATE TABLE ref.Countries (
    Code               char(2)        NOT NULL CONSTRAINT PK_Countries PRIMARY KEY,
    NameAr             nvarchar(100)  NOT NULL,
    NameEn             nvarchar(100)  NOT NULL,
    Currency           char(3)        NOT NULL,
    PhonePrefix        varchar(5)     NOT NULL,
    EInvoicingProvider varchar(10)    NOT NULL CONSTRAINT CK_Countries_EInv CHECK (EInvoicingProvider IN ('ZATCA','ETA')),
    WeekStart          tinyint        NOT NULL,
    RefVersion         int            NOT NULL CONSTRAINT DF_Countries_RefVersion DEFAULT (1)
);
CREATE TABLE ref.TaxRates (
    Id            uniqueidentifier NOT NULL CONSTRAINT PK_TaxRates PRIMARY KEY, -- GUID ثابت (حتمي) متطابق في كل القواعد
    CountryCode   char(2)          NOT NULL CONSTRAINT FK_TaxRates_Countries REFERENCES ref.Countries(Code),
    Category      varchar(10)      NOT NULL CONSTRAINT CK_TaxRates_Category CHECK (Category IN ('Standard','Zero','Exempt')),
    Rate          decimal(5,2)     NOT NULL CONSTRAINT CK_TaxRates_Rate CHECK (Rate BETWEEN 0 AND 100),
    EffectiveFrom date             NOT NULL,
    EffectiveTo   date             NULL,
    CONSTRAINT CK_TaxRates_Period CHECK (EffectiveTo IS NULL OR EffectiveTo > EffectiveFrom)
);
GO

/* ---------- 3) الترقيم التجاري لكل جهة (بديل SEQUENCE/IDENTITY) ---------- */
CREATE TABLE core.NumberSequences (
    TenantId    uniqueidentifier NOT NULL,
    SequenceKey varchar(50)      NOT NULL,   -- مثل: MemberNo ، INV:Invoice ، INV:CreditNote
    ScopeId     uniqueidentifier NOT NULL,   -- الجهة أو الشركة أو وحدة الفوترة (EGS) أو الفرع
    Prefix      nvarchar(20)     NOT NULL CONSTRAINT DF_NumberSequences_Prefix DEFAULT (N''),
    NextValue   bigint           NOT NULL CONSTRAINT DF_NumberSequences_Next DEFAULT (1),
    RowVersion  rowversion       NOT NULL,
    CONSTRAINT PK_NumberSequences PRIMARY KEY CLUSTERED (TenantId, SequenceKey, ScopeId),
    CONSTRAINT CK_NumberSequences_Next CHECK (NextValue >= 1)
);
GO
/* يُستدعى داخل معاملة العملية نفسها، فيبقى الترقيم متصلاً دون فجوات (متطلب الفواتير) */
CREATE PROCEDURE core.usp_NextNumber
    @TenantId uniqueidentifier, @SequenceKey varchar(50), @ScopeId uniqueidentifier,
    @Value bigint OUTPUT
AS
BEGIN
    SET NOCOUNT ON;
    UPDATE core.NumberSequences WITH (UPDLOCK, ROWLOCK)
       SET @Value = NextValue, NextValue = NextValue + 1
     WHERE TenantId = @TenantId AND SequenceKey = @SequenceKey AND ScopeId = @ScopeId;
    IF @@ROWCOUNT = 0
    BEGIN
        BEGIN TRY
            INSERT core.NumberSequences (TenantId, SequenceKey, ScopeId, NextValue)
            VALUES (@TenantId, @SequenceKey, @ScopeId, 2);
            SET @Value = 1;
        END TRY
        BEGIN CATCH
            IF ERROR_NUMBER() NOT IN (2627, 2601) THROW;   -- سباق إنشاء متزامن: أعد المحاولة
            UPDATE core.NumberSequences WITH (UPDLOCK, ROWLOCK)
               SET @Value = NextValue, NextValue = NextValue + 1
             WHERE TenantId = @TenantId AND SequenceKey = @SequenceKey AND ScopeId = @ScopeId;
        END CATCH
    END
END;
GO

/* ---------- 4) الهيكل التنظيمي ---------- */
CREATE TABLE org.Companies (
    TenantId        uniqueidentifier NOT NULL,
    Id              uniqueidentifier NOT NULL,
    LegalNameAr     nvarchar(200)    NOT NULL,
    LegalNameEn     nvarchar(200)    NULL,
    CountryCode     char(2)          NOT NULL CONSTRAINT FK_Companies_Countries REFERENCES ref.Countries(Code),
    CommercialRegNo nvarchar(30)     NOT NULL,
    TaxNumber       nvarchar(30)     NOT NULL,
    Currency        char(3)          NOT NULL,
    AddressJson     nvarchar(max)    NOT NULL CONSTRAINT CK_Companies_Address CHECK (ISJSON(AddressJson) = 1),
    CreatedAt  datetime2(3) NOT NULL CONSTRAINT DF_Companies_CreatedAt DEFAULT (SYSUTCDATETIME()),
    CreatedBy  uniqueidentifier NULL,
    UpdatedAt  datetime2(3) NULL,
    UpdatedBy  uniqueidentifier NULL,
    IsDeleted  bit NOT NULL CONSTRAINT DF_Companies_IsDeleted DEFAULT (0),
    RowVersion rowversion NOT NULL,
    CONSTRAINT PK_Companies PRIMARY KEY CLUSTERED (TenantId, Id)
);
CREATE UNIQUE INDEX UX_Companies_TaxNumber ON org.Companies (TenantId, TaxNumber) WHERE IsDeleted = 0;

CREATE TABLE org.Branches (
    TenantId     uniqueidentifier NOT NULL,
    Id           uniqueidentifier NOT NULL,
    CompanyId    uniqueidentifier NOT NULL,
    Code         varchar(20)      NOT NULL,
    NameAr       nvarchar(150)    NOT NULL,
    NameEn       nvarchar(150)    NULL,
    TimeZone     varchar(50)      NOT NULL,
    GenderPolicy varchar(10)      NOT NULL CONSTRAINT CK_Branches_Gender CHECK (GenderPolicy IN ('Male','Female','Mixed','Scheduled')),
    Capacity     int              NOT NULL CONSTRAINT CK_Branches_Capacity CHECK (Capacity > 0),
    Status       varchar(20)      NOT NULL CONSTRAINT CK_Branches_Status CHECK (Status IN ('Active','TemporarilyClosed','Closed')),
    CreatedAt  datetime2(3) NOT NULL CONSTRAINT DF_Branches_CreatedAt DEFAULT (SYSUTCDATETIME()),
    CreatedBy  uniqueidentifier NULL,
    UpdatedAt  datetime2(3) NULL,
    UpdatedBy  uniqueidentifier NULL,
    IsDeleted  bit NOT NULL CONSTRAINT DF_Branches_IsDeleted DEFAULT (0),
    RowVersion rowversion NOT NULL,
    CONSTRAINT PK_Branches PRIMARY KEY CLUSTERED (TenantId, Id),
    CONSTRAINT FK_Branches_Companies FOREIGN KEY (TenantId, CompanyId) REFERENCES org.Companies (TenantId, Id)
);
CREATE UNIQUE INDEX UX_Branches_Code ON org.Branches (TenantId, Code) WHERE IsDeleted = 0;
CREATE INDEX IX_Branches_Company ON org.Branches (TenantId, CompanyId);
GO

/* ---------- 5) الهوية: مستخدمو الجهة يعيشون داخل قاعدة الجهة وينتقلون معها ---------- */
CREATE TABLE [identity].Users (
    TenantId          uniqueidentifier NOT NULL,
    Id                uniqueidentifier NOT NULL,
    FullNameAr        nvarchar(150)    NOT NULL,
    FullNameEn        nvarchar(150)    NULL,
    Email             nvarchar(150)    NOT NULL,
    NormalizedEmail   AS UPPER(Email) PERSISTED,
    Phone             varchar(20)      NULL,
    PasswordHash      nvarchar(500)    NULL,
    MfaEnabled        bit              NOT NULL CONSTRAINT DF_Users_Mfa DEFAULT (0),
    MfaSecretRef      nvarchar(200)    NULL,
    Status            varchar(10)      NOT NULL CONSTRAINT CK_Users_Status CHECK (Status IN ('Invited','Active','Locked','Disabled')),
    PreferredLanguage char(2)          NOT NULL CONSTRAINT CK_Users_Lang CHECK (PreferredLanguage IN ('ar','en')),
    EmployeeId        uniqueidentifier NULL,     -- مرجع منطقي إلى hr.Employees (لا FK بين الوحدات)
    CreatedAt  datetime2(3) NOT NULL CONSTRAINT DF_Users_CreatedAt DEFAULT (SYSUTCDATETIME()),
    CreatedBy  uniqueidentifier NULL,
    UpdatedAt  datetime2(3) NULL,
    UpdatedBy  uniqueidentifier NULL,
    IsDeleted  bit NOT NULL CONSTRAINT DF_Users_IsDeleted DEFAULT (0),
    RowVersion rowversion NOT NULL,
    CONSTRAINT PK_Users PRIMARY KEY CLUSTERED (TenantId, Id)
);
CREATE UNIQUE INDEX UX_Users_Email ON [identity].Users (TenantId, NormalizedEmail) WHERE IsDeleted = 0;

CREATE TABLE [identity].Roles (
    TenantId       uniqueidentifier NOT NULL,
    Id             uniqueidentifier NOT NULL,
    Code           varchar(50)      NOT NULL,
    NameAr         nvarchar(100)    NOT NULL,
    NameEn         nvarchar(100)    NULL,
    IsSystem       bit              NOT NULL,  -- نسخة من الأدوار الافتراضية تُزرع لكل جهة بـ GUID حتمي
    ApprovalLimits nvarchar(max)    NULL CONSTRAINT CK_Roles_Limits CHECK (ApprovalLimits IS NULL OR ISJSON(ApprovalLimits) = 1),
    CreatedAt  datetime2(3) NOT NULL CONSTRAINT DF_Roles_CreatedAt DEFAULT (SYSUTCDATETIME()),
    CreatedBy  uniqueidentifier NULL,
    UpdatedAt  datetime2(3) NULL,
    UpdatedBy  uniqueidentifier NULL,
    IsDeleted  bit NOT NULL CONSTRAINT DF_Roles_IsDeleted DEFAULT (0),
    RowVersion rowversion NOT NULL,
    CONSTRAINT PK_Roles PRIMARY KEY CLUSTERED (TenantId, Id)
);
CREATE UNIQUE INDEX UX_Roles_Code ON [identity].Roles (TenantId, Code) WHERE IsDeleted = 0;

CREATE TABLE [identity].UserRoleAssignments (
    TenantId  uniqueidentifier NOT NULL,
    Id        uniqueidentifier NOT NULL,
    UserId    uniqueidentifier NOT NULL,
    RoleId    uniqueidentifier NOT NULL,
    ScopeType varchar(10)      NOT NULL CONSTRAINT CK_URA_ScopeType CHECK (ScopeType IN ('Tenant','Company','Branch')),
    ScopeId   uniqueidentifier NULL,
    CreatedAt  datetime2(3) NOT NULL CONSTRAINT DF_URA_CreatedAt DEFAULT (SYSUTCDATETIME()),
    CreatedBy  uniqueidentifier NULL,
    IsDeleted  bit NOT NULL CONSTRAINT DF_URA_IsDeleted DEFAULT (0),
    RowVersion rowversion NOT NULL,
    CONSTRAINT PK_UserRoleAssignments PRIMARY KEY CLUSTERED (TenantId, Id),
    CONSTRAINT FK_URA_Users FOREIGN KEY (TenantId, UserId) REFERENCES [identity].Users (TenantId, Id),
    CONSTRAINT FK_URA_Roles FOREIGN KEY (TenantId, RoleId) REFERENCES [identity].Roles (TenantId, Id),
    CONSTRAINT CK_URA_Scope CHECK ((ScopeType = 'Tenant' AND ScopeId IS NULL) OR (ScopeType <> 'Tenant' AND ScopeId IS NOT NULL))
);
CREATE INDEX IX_URA_User ON [identity].UserRoleAssignments (TenantId, UserId) INCLUDE (RoleId, ScopeType, ScopeId);
GO

/* ---------- 6) المشتركون والعضويات ---------- */
CREATE TABLE membership.Members (
    TenantId         uniqueidentifier NOT NULL,
    Id               uniqueidentifier NOT NULL,
    MemberAccountId  uniqueidentifier NULL,     -- الحساب العالمي في قاعدة الكتالوج (مرجع منطقي)
    MemberNo         varchar(20)      NOT NULL,
    FirstNameAr      nvarchar(50)     NOT NULL,
    LastNameAr       nvarchar(50)     NOT NULL,
    FirstNameEn      nvarchar(50)     NULL,
    LastNameEn       nvarchar(50)     NULL,
    IdentityTypeCode varchar(30)      NOT NULL,
    IdentityNoEnc    varbinary(256)   NOT NULL, -- مشفر على مستوى التطبيق
    IdentityNoHash   binary(32)       NOT NULL, -- HMAC للبحث ومنع التكرار دون فك التشفير
    Gender           char(1)          NOT NULL CONSTRAINT CK_Members_Gender CHECK (Gender IN ('M','F')),
    BirthDate        date             NOT NULL,
    Phone            varchar(20)      NOT NULL,
    Email            nvarchar(150)    NULL,
    HomeBranchId     uniqueidentifier NOT NULL,
    Status           varchar(12)      NOT NULL CONSTRAINT CK_Members_Status CHECK (Status IN ('Lead','Active','Frozen','Expired','Blacklisted')),
    Source           varchar(10)      NOT NULL CONSTRAINT CK_Members_Source CHECK (Source IN ('WalkIn','App','Import','Referral','Campaign')),
    CreatedAt  datetime2(3) NOT NULL CONSTRAINT DF_Members_CreatedAt DEFAULT (SYSUTCDATETIME()),
    CreatedBy  uniqueidentifier NULL,
    UpdatedAt  datetime2(3) NULL,
    UpdatedBy  uniqueidentifier NULL,
    IsDeleted  bit NOT NULL CONSTRAINT DF_Members_IsDeleted DEFAULT (0),
    RowVersion rowversion NOT NULL,
    CONSTRAINT PK_Members PRIMARY KEY CLUSTERED (TenantId, Id),
    CONSTRAINT CK_Members_BirthDate CHECK (BirthDate > '1900-01-01')
);
-- HomeBranchId مرجع منطقي إلى org (وحدة أخرى) ويُفحص بإجراء السلامة
CREATE UNIQUE INDEX UX_Members_MemberNo   ON membership.Members (TenantId, MemberNo) WHERE IsDeleted = 0;
CREATE UNIQUE INDEX UX_Members_IdentityNo ON membership.Members (TenantId, IdentityTypeCode, IdentityNoHash) WHERE IsDeleted = 0;
CREATE INDEX IX_Members_Phone      ON membership.Members (TenantId, Phone) WHERE IsDeleted = 0;
CREATE INDEX IX_Members_HomeBranch ON membership.Members (TenantId, HomeBranchId, Status) WHERE IsDeleted = 0;

CREATE TABLE membership.MembershipTypes (
    TenantId           uniqueidentifier NOT NULL,
    Id                 uniqueidentifier NOT NULL,
    NameAr             nvarchar(150)    NOT NULL,
    NameEn             nvarchar(150)    NULL,
    Kind               varchar(12)      NOT NULL CONSTRAINT CK_MT_Kind CHECK (Kind IN ('TimeBased','VisitBased','DayPass')),
    DurationValue      int              NOT NULL CONSTRAINT CK_MT_Duration CHECK (DurationValue > 0),
    DurationUnit       varchar(5)       NOT NULL CONSTRAINT CK_MT_Unit CHECK (DurationUnit IN ('Day','Month')),
    VisitCount         int              NULL,
    Price              decimal(18,2)    NOT NULL CONSTRAINT CK_MT_Price CHECK (Price >= 0),
    JoiningFee         decimal(18,2)    NULL,
    TaxCategory        varchar(10)      NOT NULL,
    BranchScope        varchar(20)      NOT NULL CONSTRAINT CK_MT_Scope CHECK (BranchScope IN ('SingleSelectable','List','All')),
    FreezeDaysAllowed  int              NOT NULL CONSTRAINT DF_MT_FreezeDays DEFAULT (0),
    FreezeTimesAllowed int              NOT NULL CONSTRAINT DF_MT_FreezeTimes DEFAULT (0),
    IsActive           bit              NOT NULL CONSTRAINT DF_MT_IsActive DEFAULT (1),
    CreatedAt  datetime2(3) NOT NULL CONSTRAINT DF_MT_CreatedAt DEFAULT (SYSUTCDATETIME()),
    CreatedBy  uniqueidentifier NULL,
    UpdatedAt  datetime2(3) NULL,
    UpdatedBy  uniqueidentifier NULL,
    IsDeleted  bit NOT NULL CONSTRAINT DF_MT_IsDeleted DEFAULT (0),
    RowVersion rowversion NOT NULL,
    CONSTRAINT PK_MembershipTypes PRIMARY KEY CLUSTERED (TenantId, Id),
    CONSTRAINT CK_MT_Visits CHECK ((Kind = 'VisitBased' AND VisitCount > 0) OR (Kind <> 'VisitBased'))
);
-- جدول ربط بدل حقل JSON (BranchIds) لضمان السلامة وإمكانية فصل الفروع
CREATE TABLE membership.MembershipTypeBranches (
    TenantId         uniqueidentifier NOT NULL,
    MembershipTypeId uniqueidentifier NOT NULL,
    BranchId         uniqueidentifier NOT NULL,
    CONSTRAINT PK_MembershipTypeBranches PRIMARY KEY CLUSTERED (TenantId, MembershipTypeId, BranchId),
    CONSTRAINT FK_MTB_Types FOREIGN KEY (TenantId, MembershipTypeId) REFERENCES membership.MembershipTypes (TenantId, Id)
);

CREATE TABLE membership.Memberships (
    TenantId             uniqueidentifier NOT NULL,
    Id                   uniqueidentifier NOT NULL,
    MemberId             uniqueidentifier NOT NULL,
    MembershipTypeId     uniqueidentifier NOT NULL,
    SoldAtBranchId       uniqueidentifier NOT NULL, -- فرع الإرساء: يحدد مالك السجل عند فصل الفروع
    TermsSnapshot        nvarchar(max)    NOT NULL CONSTRAINT CK_MS_Terms CHECK (ISJSON(TermsSnapshot) = 1),
    StartDate            date             NOT NULL,
    EndDate              date             NOT NULL,
    RemainingVisits      int              NULL,
    FreezeDaysLeft       int              NOT NULL,
    FreezeTimesLeft      int              NOT NULL,
    Status               varchar(12)      NOT NULL CONSTRAINT CK_MS_Status CHECK (Status IN ('Pending','Active','Frozen','Expired','Cancelled','Transferred')),
    AutoRenew            bit              NOT NULL CONSTRAINT DF_MS_AutoRenew DEFAULT (0),
    InvoiceLineId        uniqueidentifier NOT NULL, -- مرجع منطقي إلى sales
    PreviousMembershipId uniqueidentifier NULL,
    CreatedAt  datetime2(3) NOT NULL CONSTRAINT DF_MS_CreatedAt DEFAULT (SYSUTCDATETIME()),
    CreatedBy  uniqueidentifier NULL,
    UpdatedAt  datetime2(3) NULL,
    UpdatedBy  uniqueidentifier NULL,
    IsDeleted  bit NOT NULL CONSTRAINT DF_MS_IsDeleted DEFAULT (0),
    RowVersion rowversion NOT NULL,
    CONSTRAINT PK_Memberships PRIMARY KEY CLUSTERED (TenantId, Id),
    CONSTRAINT FK_MS_Members  FOREIGN KEY (TenantId, MemberId) REFERENCES membership.Members (TenantId, Id),
    CONSTRAINT FK_MS_Types    FOREIGN KEY (TenantId, MembershipTypeId) REFERENCES membership.MembershipTypes (TenantId, Id),
    CONSTRAINT FK_MS_Previous FOREIGN KEY (TenantId, PreviousMembershipId) REFERENCES membership.Memberships (TenantId, Id),
    CONSTRAINT CK_MS_Dates CHECK (EndDate >= StartDate),
    CONSTRAINT CK_MS_Freeze CHECK (FreezeDaysLeft >= 0 AND FreezeTimesLeft >= 0)
);
CREATE INDEX IX_MS_Member  ON membership.Memberships (TenantId, MemberId, Status) INCLUDE (StartDate, EndDate);
CREATE INDEX IX_MS_Expiry  ON membership.Memberships (TenantId, EndDate) INCLUDE (MemberId, AutoRenew) WHERE Status IN ('Active','Frozen');

CREATE TABLE membership.MembershipAllowedBranches (
    TenantId     uniqueidentifier NOT NULL,
    MembershipId uniqueidentifier NOT NULL,
    BranchId     uniqueidentifier NOT NULL,
    CONSTRAINT PK_MembershipAllowedBranches PRIMARY KEY CLUSTERED (TenantId, MembershipId, BranchId),
    CONSTRAINT FK_MAB_Memberships FOREIGN KEY (TenantId, MembershipId) REFERENCES membership.Memberships (TenantId, Id)
);
CREATE INDEX IX_MAB_Branch ON membership.MembershipAllowedBranches (TenantId, BranchId);
GO

/* ---------- 7) المبيعات والفواتير ---------- */
CREATE TABLE sales.Invoices (
    TenantId          uniqueidentifier NOT NULL,
    Id                uniqueidentifier NOT NULL,
    CompanyId         uniqueidentifier NOT NULL,
    BranchId          uniqueidentifier NOT NULL,
    EInvoiceUnitId    uniqueidentifier NOT NULL, -- وحدة الفوترة (EGS لـ ZATCA / نقطة الإصدار لـ ETA) مرتبطة بالفرع
    MemberId          uniqueidentifier NULL,
    DocType           varchar(10)      NOT NULL CONSTRAINT CK_Inv_DocType CHECK (DocType IN ('Invoice','CreditNote','DebitNote')),
    InvoiceKind       varchar(10)      NOT NULL CONSTRAINT CK_Inv_Kind CHECK (InvoiceKind IN ('Simplified','Standard')),
    Number            varchar(30)      NOT NULL,
    IssueDateTime     datetime2(3)     NOT NULL,
    OriginalInvoiceId uniqueidentifier NULL,
    BuyerTaxNumber    nvarchar(30)     NULL,
    BuyerName         nvarchar(200)    NULL,
    Currency          char(3)          NOT NULL,
    Subtotal          decimal(18,2)    NOT NULL,
    DiscountTotal     decimal(18,2)    NOT NULL CONSTRAINT DF_Inv_Discount DEFAULT (0),
    TaxTotal          decimal(18,2)    NOT NULL,
    Total             decimal(18,2)    NOT NULL,
    EInvoiceStatus    varchar(25)      NOT NULL CONSTRAINT CK_Inv_EStatus CHECK (EInvoiceStatus IN ('Pending','Submitted','Accepted','AcceptedWithWarnings','Rejected')),
    EInvoiceUuid      uniqueidentifier NULL,
    InvoiceHash       varchar(100)     NULL,
    PreviousHash      varchar(100)     NULL,
    IcvCounter        bigint           NULL,  -- عداد ZATCA لكل وحدة فوترة
    CreatedAt  datetime2(3) NOT NULL CONSTRAINT DF_Inv_CreatedAt DEFAULT (SYSUTCDATETIME()),
    CreatedBy  uniqueidentifier NULL,
    RowVersion rowversion NOT NULL,          -- لا IsDeleted: الفاتورة لا تُحذف (BRL-04)
    CONSTRAINT PK_Invoices PRIMARY KEY CLUSTERED (TenantId, Id),
    CONSTRAINT FK_Inv_Original FOREIGN KEY (TenantId, OriginalInvoiceId) REFERENCES sales.Invoices (TenantId, Id),
    CONSTRAINT CK_Inv_Totals CHECK (Total = Subtotal - DiscountTotal + TaxTotal),
    CONSTRAINT CK_Inv_NoteNeedsOriginal CHECK (DocType = 'Invoice' OR OriginalInvoiceId IS NOT NULL),
    CONSTRAINT CK_Inv_B2B CHECK (InvoiceKind = 'Simplified' OR BuyerTaxNumber IS NOT NULL)
);
CREATE UNIQUE INDEX UX_Inv_Number  ON sales.Invoices (TenantId, EInvoiceUnitId, DocType, Number);
CREATE UNIQUE INDEX UX_Inv_Icv     ON sales.Invoices (TenantId, EInvoiceUnitId, IcvCounter) WHERE IcvCounter IS NOT NULL;
CREATE INDEX IX_Inv_BranchDate     ON sales.Invoices (TenantId, BranchId, IssueDateTime) INCLUDE (Total, TaxTotal, DocType);
CREATE INDEX IX_Inv_Member         ON sales.Invoices (TenantId, MemberId) WHERE MemberId IS NOT NULL;
CREATE INDEX IX_Inv_EPending       ON sales.Invoices (TenantId, EInvoiceStatus) WHERE EInvoiceStatus IN ('Pending','Submitted','Rejected');

CREATE TABLE sales.InvoiceLines (
    TenantId    uniqueidentifier NOT NULL,
    Id          uniqueidentifier NOT NULL,
    InvoiceId   uniqueidentifier NOT NULL,
    LineNumber      smallint         NOT NULL,
    ItemType    varchar(12)      NOT NULL CONSTRAINT CK_IL_ItemType CHECK (ItemType IN ('Membership','Fee','Class','Product','PtPackage')),
    ItemRefId   uniqueidentifier NULL,
    Description nvarchar(300)    NOT NULL,
    Qty         decimal(18,3)    NOT NULL CONSTRAINT CK_IL_Qty CHECK (Qty > 0),
    UnitPrice   decimal(18,2)    NOT NULL,
    Discount    decimal(18,2)    NOT NULL CONSTRAINT DF_IL_Discount DEFAULT (0),
    TaxRate     decimal(5,2)     NOT NULL,
    TaxAmount   decimal(18,2)    NOT NULL,
    LineTotal   decimal(18,2)    NOT NULL,
    RowVersion rowversion NOT NULL,
    CONSTRAINT PK_InvoiceLines PRIMARY KEY CLUSTERED (TenantId, Id),
    CONSTRAINT FK_IL_Invoices FOREIGN KEY (TenantId, InvoiceId) REFERENCES sales.Invoices (TenantId, Id)
);
CREATE UNIQUE INDEX UX_IL_InvoiceLine ON sales.InvoiceLines (TenantId, InvoiceId, LineNumber);
GO

/* ---------- 8) سجل الدخول: جدول عالي الحجم مقسم شهرياً ---------- */
CREATE PARTITION FUNCTION pf_Monthly (datetime2(3))
AS RANGE RIGHT FOR VALUES ('2026-10-01','2026-11-01','2026-12-01','2027-01-01','2027-02-01','2027-03-01');
CREATE PARTITION SCHEME ps_Monthly AS PARTITION pf_Monthly ALL TO ([PRIMARY]);
GO
CREATE TABLE access.AccessLogs (
    TenantId         uniqueidentifier NOT NULL,
    Id               uniqueidentifier NOT NULL,
    OccurredAt       datetime2(3)     NOT NULL,
    BranchId         uniqueidentifier NOT NULL,
    DeviceId         uniqueidentifier NULL,
    MemberId         uniqueidentifier NULL,
    MembershipId     uniqueidentifier NULL,
    Direction        char(3)          NOT NULL CONSTRAINT CK_AL_Direction CHECK (Direction IN ('In','Out')),
    Result           varchar(10)      NOT NULL CONSTRAINT CK_AL_Result CHECK (Result IN ('Granted','Denied')),
    DenyCode         varchar(40)      NULL,
    IsManualOverride bit              NOT NULL CONSTRAINT DF_AL_Manual DEFAULT (0),
    OverrideBy       uniqueidentifier NULL,
    WasOffline       bit              NOT NULL CONSTRAINT DF_AL_Offline DEFAULT (0),
    SyncedAt         datetime2(3)     NOT NULL CONSTRAINT DF_AL_SyncedAt DEFAULT (SYSUTCDATETIME()),
    CONSTRAINT PK_AccessLogs PRIMARY KEY CLUSTERED (TenantId, OccurredAt, Id) ON ps_Monthly (OccurredAt)
);
CREATE INDEX IX_AL_BranchTime ON access.AccessLogs (TenantId, BranchId, OccurredAt) INCLUDE (Result) ON ps_Monthly (OccurredAt);
CREATE INDEX IX_AL_Member     ON access.AccessLogs (TenantId, MemberId, OccurredAt) WHERE MemberId IS NOT NULL ON ps_Monthly (OccurredAt);
GO

/* ---------- 9) سجل التدقيق (إلحاقي، بسلسلة Hash لكل جهة) ---------- */
CREATE TABLE audit.AuditLog (
    TenantId   uniqueidentifier NOT NULL,
    Id         uniqueidentifier NOT NULL,
    OccurredAt datetime2(3)     NOT NULL,
    BranchId   uniqueidentifier NULL,
    ActorId    uniqueidentifier NULL,
    ActorType  varchar(10)      NOT NULL CONSTRAINT CK_Audit_ActorType CHECK (ActorType IN ('Staff','Member','Platform','System')),
    Action     varchar(100)     NOT NULL,
    EntityType varchar(100)     NULL,
    EntityId   uniqueidentifier NULL,
    BeforeJson nvarchar(max)    NULL,
    AfterJson  nvarchar(max)    NULL,
    IpAddress  varchar(45)      NULL,
    UserAgent  nvarchar(300)    NULL,
    TraceId    varchar(32)      NULL,
    PrevHash   binary(32)       NULL,
    RowHash    binary(32)       NOT NULL,
    CONSTRAINT PK_AuditLog PRIMARY KEY CLUSTERED (TenantId, OccurredAt, Id) ON ps_Monthly (OccurredAt)
);
CREATE INDEX IX_Audit_Entity ON audit.AuditLog (TenantId, EntityType, EntityId, OccurredAt) ON ps_Monthly (OccurredAt);
GO

/* ---------- 10) Outbox للأحداث بين الوحدات ---------- */
CREATE TABLE infra.OutboxMessages (
    TenantId      uniqueidentifier NOT NULL,
    Id            uniqueidentifier NOT NULL,
    OccurredAt    datetime2(3)     NOT NULL,
    EventType     varchar(150)     NOT NULL,
    PayloadJson   nvarchar(max)    NOT NULL,
    ProcessedAt   datetime2(3)     NULL,
    Attempts      int              NOT NULL CONSTRAINT DF_Outbox_Attempts DEFAULT (0),
    LastError     nvarchar(2000)   NULL,
    CONSTRAINT PK_OutboxMessages PRIMARY KEY CLUSTERED (TenantId, Id)
);
CREATE INDEX IX_Outbox_Pending ON infra.OutboxMessages (OccurredAt) INCLUDE (TenantId) WHERE ProcessedAt IS NULL;
GO

/* ---------- 11) صلاحيات الأدوار ---------- */
GRANT SELECT, INSERT, UPDATE, DELETE ON SCHEMA::org        TO nadione_app;
GRANT SELECT, INSERT, UPDATE, DELETE ON SCHEMA::[identity] TO nadione_app;
GRANT SELECT, INSERT, UPDATE, DELETE ON SCHEMA::membership TO nadione_app;
GRANT SELECT, INSERT, UPDATE         ON SCHEMA::sales      TO nadione_app;   -- لا حذف للفواتير
GRANT SELECT, INSERT                 ON SCHEMA::access     TO nadione_app;
GRANT SELECT, INSERT                 ON SCHEMA::audit      TO nadione_app;   -- إلحاقي فقط
GRANT SELECT, INSERT, UPDATE         ON SCHEMA::infra      TO nadione_app;
GRANT SELECT, INSERT, UPDATE         ON SCHEMA::core       TO nadione_app;
GRANT EXECUTE                        ON SCHEMA::core       TO nadione_app;
GRANT SELECT                         ON SCHEMA::ref        TO nadione_app;
DENY  UPDATE, DELETE                 ON SCHEMA::audit      TO nadione_app;
DENY  DELETE                         ON SCHEMA::sales      TO nadione_app;
GRANT SELECT ON SCHEMA::org TO nadione_reporting;
GRANT SELECT ON SCHEMA::membership TO nadione_reporting;
GRANT SELECT ON SCHEMA::sales TO nadione_reporting;
GRANT SELECT ON SCHEMA::access TO nadione_reporting;
GO

/* ---------- 12) تطبيق سياسة RLS آلياً على كل جدول يحمل TenantId ---------- */
CREATE PROCEDURE sec.usp_ApplyTenantPolicy
AS
BEGIN
    SET NOCOUNT ON;
    DECLARE @sql nvarchar(max) = N'';
    IF EXISTS (SELECT 1 FROM sys.security_policies WHERE name = N'TenantPolicy' AND schema_id = SCHEMA_ID(N'sec'))
        EXEC (N'DROP SECURITY POLICY sec.TenantPolicy;');

    SELECT @sql = STRING_AGG(CONVERT(nvarchar(max),
             N'ADD FILTER PREDICATE sec.fn_TenantAccess(TenantId) ON ' + QUOTENAME(s.name) + N'.' + QUOTENAME(t.name) + N', ' +
             N'ADD BLOCK PREDICATE sec.fn_TenantAccess(TenantId) ON '  + QUOTENAME(s.name) + N'.' + QUOTENAME(t.name) + N' AFTER INSERT, ' +
             N'ADD BLOCK PREDICATE sec.fn_TenantAccess(TenantId) ON '  + QUOTENAME(s.name) + N'.' + QUOTENAME(t.name) + N' AFTER UPDATE'), N', ')
      FROM sys.tables t
      JOIN sys.schemas s ON s.schema_id = t.schema_id
      JOIN sys.columns c ON c.object_id = t.object_id AND c.name = N'TenantId'
     WHERE s.name NOT IN (N'sec', N'ref');

    SET @sql = N'CREATE SECURITY POLICY sec.TenantPolicy ' + @sql + N' WITH (STATE = ON, SCHEMABINDING = ON);';
    EXEC (@sql);
END;
GO
