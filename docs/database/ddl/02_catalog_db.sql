/* =====================================================================
   NadiOne – Regional Catalog Database (قاعدة الكتالوج لكل منطقة: السعودية / مصر)
   لا تحتوي بيانات تشغيل الجهات؛ فقط سجل الجهات وأماكن بياناتها والاشتراكات
   والحساب العالمي للمشترك وسجل عمليات النقل.
   ===================================================================== */
SET NOCOUNT ON;
SET QUOTED_IDENTIFIER ON;
SET ANSI_NULLS ON;
GO
CREATE SCHEMA platform;
GO
CREATE TABLE platform.Tenants (
    Id              uniqueidentifier NOT NULL CONSTRAINT PK_Tenants PRIMARY KEY CLUSTERED,
    Code            varchar(30)      NOT NULL CONSTRAINT UX_Tenants_Code UNIQUE,
    NameAr          nvarchar(200)    NOT NULL,
    NameEn          nvarchar(200)    NULL,
    CountryCode     char(2)          NOT NULL,
    Status          varchar(12)      NOT NULL CONSTRAINT CK_Tenants_Status CHECK (Status IN ('Draft','Trial','Active','PastDue','Suspended','Cancelled','Archived')),
    StorageMode     varchar(10)      NOT NULL CONSTRAINT CK_Tenants_Storage CHECK (StorageMode IN ('Shared','Separate','Dedicated')),
    OperationalLock varchar(12)      NULL CONSTRAINT CK_Tenants_Lock CHECK (OperationalLock IN ('ReadOnly','Moving')), -- يمنع الكتابة أثناء القطع
    ParentTenantId  uniqueidentifier NULL, -- للجهة الناتجة عن فصل فروع من جهة أخرى
    DefaultLanguage char(2)          NOT NULL,
    CreatedAt       datetime2(3)     NOT NULL CONSTRAINT DF_Tenants_CreatedAt DEFAULT (SYSUTCDATETIME()),
    RowVersion      rowversion       NOT NULL
);
CREATE TABLE platform.TenantDatabases (
    Id                  uniqueidentifier NOT NULL CONSTRAINT PK_TenantDatabases PRIMARY KEY CLUSTERED,
    TenantId            uniqueidentifier NOT NULL CONSTRAINT FK_TDB_Tenants REFERENCES platform.Tenants(Id),
    DatabaseKey         varchar(60)      NOT NULL, -- مثل: sa-shared-01 أو sa-t-alnokhba
    ConnectionSecretRef nvarchar(200)    NOT NULL, -- مرجع خزنة الأسرار، لا سلسلة الاتصال
    Region              varchar(20)      NOT NULL,
    SchemaVersion       varchar(50)      NOT NULL,
    IsCurrent           bit              NOT NULL,
    ActivatedAt         datetime2(3)     NOT NULL,
    RetiredAt           datetime2(3)     NULL,
    RowVersion          rowversion       NOT NULL
);
-- جهة واحدة لها قاعدة حالية واحدة فقط؛ والسجلات السابقة تبقى للتاريخ وللتراجع
CREATE UNIQUE INDEX UX_TDB_Current ON platform.TenantDatabases (TenantId) WHERE IsCurrent = 1;

CREATE TABLE platform.MemberAccounts (
    Id          uniqueidentifier NOT NULL CONSTRAINT PK_MemberAccounts PRIMARY KEY CLUSTERED,
    Phone       varchar(20)      NOT NULL CONSTRAINT UX_MemberAccounts_Phone UNIQUE,
    Status      varchar(10)      NOT NULL CONSTRAINT CK_MA_Status CHECK (Status IN ('Active','Blocked')),
    LastLoginAt datetime2(3)     NULL,
    CreatedAt   datetime2(3)     NOT NULL CONSTRAINT DF_MA_CreatedAt DEFAULT (SYSUTCDATETIME())
);
-- فهرس: أي جهات ينتمي لها الحساب العالمي (يُحدَّث عند النقل أو الفصل)
CREATE TABLE platform.MemberTenantLinks (
    MemberAccountId uniqueidentifier NOT NULL CONSTRAINT FK_MTL_Accounts REFERENCES platform.MemberAccounts(Id),
    TenantId        uniqueidentifier NOT NULL CONSTRAINT FK_MTL_Tenants REFERENCES platform.Tenants(Id),
    MemberId        uniqueidentifier NOT NULL,
    LinkedAt        datetime2(3)     NOT NULL CONSTRAINT DF_MTL_LinkedAt DEFAULT (SYSUTCDATETIME()),
    CONSTRAINT PK_MemberTenantLinks PRIMARY KEY CLUSTERED (MemberAccountId, TenantId)
);

/* سجل عمليات النقل والفصل */
CREATE TABLE platform.TenantMoveJobs (
    Id               uniqueidentifier NOT NULL CONSTRAINT PK_TenantMoveJobs PRIMARY KEY CLUSTERED,
    JobType          varchar(12)      NOT NULL CONSTRAINT CK_TMJ_Type CHECK (JobType IN ('Extract','CarveOut','Restore','Merge')),
    SourceTenantId   uniqueidentifier NOT NULL,
    TargetTenantId   uniqueidentifier NOT NULL, -- نفس المصدر في Extract، وجديد في CarveOut
    SourceDbKey      varchar(60)      NOT NULL,
    TargetDbKey      varchar(60)      NOT NULL,
    BranchIdsJson    nvarchar(max)    NULL CONSTRAINT CK_TMJ_Branches CHECK (BranchIdsJson IS NULL OR ISJSON(BranchIdsJson) = 1),
    Status           varchar(20)      NOT NULL CONSTRAINT CK_TMJ_Status CHECK (Status IN
                       ('Planned','PreChecked','Provisioned','BulkCopied','Syncing','CutoverStarted','Verified','Switched','Accepted','SourcePurged','RolledBack','Failed')),
    ApprovedBy       uniqueidentifier NULL,
    ScheduledCutover datetime2(3)     NULL,
    StartedAt        datetime2(3)     NULL,
    FinishedAt       datetime2(3)     NULL,
    RollbackDeadline datetime2(3)     NULL,
    Notes            nvarchar(2000)   NULL,
    RowVersion       rowversion       NOT NULL,
    CONSTRAINT CK_TMJ_CarveOut CHECK (JobType <> 'CarveOut' OR (BranchIdsJson IS NOT NULL AND TargetTenantId <> SourceTenantId))
);
CREATE TABLE platform.TenantMoveSteps (
    JobId      uniqueidentifier NOT NULL CONSTRAINT FK_TMS_Jobs REFERENCES platform.TenantMoveJobs(Id),
    StepNo     smallint         NOT NULL,
    StepCode   varchar(40)      NOT NULL,
    Status     varchar(12)      NOT NULL CONSTRAINT CK_TMS_Status CHECK (Status IN ('Pending','Running','Succeeded','Failed','Skipped')),
    StartedAt  datetime2(3)     NULL,
    FinishedAt datetime2(3)     NULL,
    Output     nvarchar(max)    NULL,
    CONSTRAINT PK_TenantMoveSteps PRIMARY KEY CLUSTERED (JobId, StepNo)
);
GO
