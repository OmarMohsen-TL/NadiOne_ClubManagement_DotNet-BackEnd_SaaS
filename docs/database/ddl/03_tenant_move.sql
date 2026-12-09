/* =====================================================================
   NadiOne – أدوات نقل جهة كاملة (Extract) أو فصل فروع إلى جهة جديدة (CarveOut)
   مرجع T-SQL للتنفيذ على نفس الخادم وللاختبارات. في الإنتاج تُنفذ نفس الخطوات
   أداة TenantMover (.NET + SqlBulkCopy) لأن القواعد قد تكون على خوادم مختلفة.
   ===================================================================== */
SET NOCOUNT ON;
SET QUOTED_IDENTIFIER ON;
SET ANSI_NULLS ON;
GO
/* كتالوج الجداول: ترتيب النسخ وقاعدة النطاق لكل جدول عند فصل الفروع.
   ScopePredicate: شرط على الصف src يحدد دخوله في النطاق؛ يُكرر حتى الثبات (يدعم السلاسل الذاتية).
   الجداول بلا Id (جداول الربط والترقيم) تُنسخ بشرط CopyPredicate.                         */
CREATE TABLE infra.TenantTableCatalog (
    SchemaName     sysname        NOT NULL,
    TableName      sysname        NOT NULL,
    CopyOrder      int            NOT NULL,
    ScopeOrder     int            NULL,
    MoveClass      varchar(20)    NOT NULL CONSTRAINT CK_TTC_Class CHECK (MoveClass IN ('TenantWide','BranchAnchored','Derived','Junction','Log','Sequence','Transient')),
    ScopePredicate nvarchar(max)  NULL,
    CopyPredicate  nvarchar(max)  NULL,
    CONSTRAINT PK_TenantTableCatalog PRIMARY KEY (SchemaName, TableName)
);
CREATE TABLE infra.MoveScopeBranches (
    JobId    uniqueidentifier NOT NULL,
    BranchId uniqueidentifier NOT NULL,
    CONSTRAINT PK_MoveScopeBranches PRIMARY KEY (JobId, BranchId)
);
CREATE TABLE infra.MoveScopeKeys (
    JobId     uniqueidentifier NOT NULL,
    TableName nvarchar(260)    NOT NULL,
    Id        uniqueidentifier NOT NULL,
    CONSTRAINT PK_MoveScopeKeys PRIMARY KEY (JobId, TableName, Id)
);
CREATE TABLE infra.MoveTableChecks (
    JobId          uniqueidentifier NOT NULL,
    TableName      nvarchar(260)    NOT NULL,
    SourceRows     bigint           NULL,
    TargetRows     bigint           NULL,
    SourceChecksum int              NULL,
    TargetChecksum int              NULL,
    IsMatch        AS CAST(CASE WHEN SourceRows = TargetRows AND ISNULL(SourceChecksum,0) = ISNULL(TargetChecksum,0) THEN 1 ELSE 0 END AS bit),
    CheckedAt      datetime2(3)     NOT NULL CONSTRAINT DF_MTC_CheckedAt DEFAULT (SYSUTCDATETIME()),
    CONSTRAINT PK_MoveTableChecks PRIMARY KEY (JobId, TableName)
);
/* المراجع المنطقية بين الوحدات (لا FK بين Schemas) لفحص السلامة بعد النقل وليلياً */
CREATE TABLE infra.LogicalReferences (
    ChildTable   nvarchar(260) NOT NULL,
    ChildColumn  sysname       NOT NULL,
    ParentTable  nvarchar(260) NOT NULL,
    Severity     varchar(10)   NOT NULL CONSTRAINT CK_LR_Severity CHECK (Severity IN ('Error','Warning')),
    CONSTRAINT PK_LogicalReferences PRIMARY KEY (ChildTable, ChildColumn)
);
CREATE TABLE infra.IntegrityFindings (
    RunId       uniqueidentifier NOT NULL,
    TenantId    uniqueidentifier NOT NULL,
    ChildTable  nvarchar(260)    NOT NULL,
    ChildColumn sysname          NOT NULL,
    Severity    varchar(10)      NOT NULL,
    OrphanCount bigint           NOT NULL,
    FoundAt     datetime2(3)     NOT NULL CONSTRAINT DF_IF_FoundAt DEFAULT (SYSUTCDATETIME()),
    CONSTRAINT PK_IntegrityFindings PRIMARY KEY (RunId, ChildTable, ChildColumn)
);
GO

/* ---------- بيانات الكتالوج ---------- */
DECLARE @inScopeBranch nvarchar(200) = N'EXISTS (SELECT 1 FROM infra.MoveScopeBranches b WHERE b.JobId = @JobId AND b.BranchId = ';
INSERT infra.TenantTableCatalog (SchemaName, TableName, CopyOrder, ScopeOrder, MoveClass, ScopePredicate, CopyPredicate) VALUES
 (N'org',N'Companies',10,2,'TenantWide',
    N'EXISTS (SELECT 1 FROM org.Branches x JOIN infra.MoveScopeBranches b ON b.JobId = @JobId AND b.BranchId = x.Id WHERE x.TenantId = src.TenantId AND x.CompanyId = src.Id)', NULL),
 (N'org',N'Branches',20,1,'BranchAnchored', @inScopeBranch + N'src.Id)', NULL),
 (N'identity',N'Roles',30,9,'TenantWide',
    N'src.IsSystem = 1 OR EXISTS (SELECT 1 FROM [identity].UserRoleAssignments a JOIN infra.MoveScopeKeys k ON k.JobId = @JobId AND k.TableName = N''identity.UserRoleAssignments'' AND k.Id = a.Id WHERE a.TenantId = src.TenantId AND a.RoleId = src.Id)', NULL),
 (N'identity',N'Users',40,7,'TenantWide',
    N'EXISTS (SELECT 1 FROM [identity].UserRoleAssignments a WHERE a.TenantId = src.TenantId AND a.UserId = src.Id AND a.IsDeleted = 0 AND (
          (a.ScopeType = ''Branch''  AND EXISTS (SELECT 1 FROM infra.MoveScopeBranches b WHERE b.JobId = @JobId AND b.BranchId = a.ScopeId))
       OR (a.ScopeType = ''Company'' AND EXISTS (SELECT 1 FROM infra.MoveScopeKeys k WHERE k.JobId = @JobId AND k.TableName = N''org.Companies'' AND k.Id = a.ScopeId))))', NULL),
 (N'identity',N'UserRoleAssignments',50,8,'Derived',
    N'EXISTS (SELECT 1 FROM infra.MoveScopeKeys k WHERE k.JobId = @JobId AND k.TableName = N''identity.Users'' AND k.Id = src.UserId) AND (
          (src.ScopeType = ''Branch''  AND EXISTS (SELECT 1 FROM infra.MoveScopeBranches b WHERE b.JobId = @JobId AND b.BranchId = src.ScopeId))
       OR (src.ScopeType = ''Company'' AND EXISTS (SELECT 1 FROM infra.MoveScopeKeys k WHERE k.JobId = @JobId AND k.TableName = N''org.Companies'' AND k.Id = src.ScopeId)))', NULL),
 (N'membership',N'Members',60,6,'TenantWide',
    @inScopeBranch + N'src.HomeBranchId)
       OR EXISTS (SELECT 1 FROM membership.Memberships m JOIN infra.MoveScopeKeys k ON k.JobId = @JobId AND k.TableName = N''membership.Memberships'' AND k.Id = m.Id WHERE m.TenantId = src.TenantId AND m.MemberId = src.Id)
       OR EXISTS (SELECT 1 FROM sales.Invoices i JOIN infra.MoveScopeKeys k ON k.JobId = @JobId AND k.TableName = N''sales.Invoices'' AND k.Id = i.Id WHERE i.TenantId = src.TenantId AND i.MemberId = src.Id)', NULL),
 (N'membership',N'MembershipTypes',70,5,'TenantWide',
    N'EXISTS (SELECT 1 FROM membership.Memberships m JOIN infra.MoveScopeKeys k ON k.JobId = @JobId AND k.TableName = N''membership.Memberships'' AND k.Id = m.Id WHERE m.TenantId = src.TenantId AND m.MembershipTypeId = src.Id)
       OR (src.IsActive = 1 AND (src.BranchScope = ''All'' OR EXISTS (SELECT 1 FROM membership.MembershipTypeBranches tb JOIN infra.MoveScopeBranches b ON b.JobId = @JobId AND b.BranchId = tb.BranchId WHERE tb.TenantId = src.TenantId AND tb.MembershipTypeId = src.Id)))', NULL),
 (N'membership',N'MembershipTypeBranches',80,NULL,'Junction', NULL,
    N'EXISTS (SELECT 1 FROM infra.MoveScopeKeys k WHERE k.JobId = @JobId AND k.TableName = N''membership.MembershipTypes'' AND k.Id = src.MembershipTypeId) AND ' + @inScopeBranch + N'src.BranchId)'),
 (N'membership',N'Memberships',90,4,'BranchAnchored',
    @inScopeBranch + N'src.SoldAtBranchId)
       OR EXISTS (SELECT 1 FROM membership.Memberships n JOIN infra.MoveScopeKeys k ON k.JobId = @JobId AND k.TableName = N''membership.Memberships'' AND k.Id = n.Id WHERE n.TenantId = src.TenantId AND n.PreviousMembershipId = src.Id)', NULL),
 (N'membership',N'MembershipAllowedBranches',100,NULL,'Junction', NULL,
    N'EXISTS (SELECT 1 FROM infra.MoveScopeKeys k WHERE k.JobId = @JobId AND k.TableName = N''membership.Memberships'' AND k.Id = src.MembershipId) AND ' + @inScopeBranch + N'src.BranchId)'),
 (N'sales',N'Invoices',110,3,'BranchAnchored',
    @inScopeBranch + N'src.BranchId)
       OR EXISTS (SELECT 1 FROM sales.Invoices n JOIN infra.MoveScopeKeys k ON k.JobId = @JobId AND k.TableName = N''sales.Invoices'' AND k.Id = n.Id WHERE n.TenantId = src.TenantId AND n.OriginalInvoiceId = src.Id)', NULL),
 (N'sales',N'InvoiceLines',120,4,'Derived',
    N'EXISTS (SELECT 1 FROM infra.MoveScopeKeys k WHERE k.JobId = @JobId AND k.TableName = N''sales.Invoices'' AND k.Id = src.InvoiceId)', NULL),
 (N'access',N'AccessLogs',130,10,'Log', @inScopeBranch + N'src.BranchId)', NULL),
 (N'audit',N'AuditLog',140,11,'Log', @inScopeBranch + N'src.BranchId)', NULL),
 (N'core',N'NumberSequences',150,NULL,'Sequence', NULL,
    N'src.ScopeId = src.TenantId
       OR EXISTS (SELECT 1 FROM infra.MoveScopeKeys k WHERE k.JobId = @JobId AND k.TableName = N''org.Companies'' AND k.Id = src.ScopeId)
       OR ' + @inScopeBranch + N'src.ScopeId)
       OR EXISTS (SELECT 1 FROM sales.Invoices i JOIN infra.MoveScopeKeys k ON k.JobId = @JobId AND k.TableName = N''sales.Invoices'' AND k.Id = i.Id WHERE i.TenantId = src.TenantId AND i.EInvoiceUnitId = src.ScopeId)'),
 (N'infra',N'OutboxMessages',160,NULL,'Transient', NULL, N'1 = 0');  -- يجب تفريغه قبل القطع؛ لا يُنسخ

INSERT infra.LogicalReferences (ChildTable, ChildColumn, ParentTable, Severity) VALUES
 (N'membership.Members',     N'HomeBranchId',   N'org.Branches',        'Error'),
 (N'membership.Memberships', N'SoldAtBranchId', N'org.Branches',        'Error'),
 (N'membership.Memberships', N'InvoiceLineId',  N'sales.InvoiceLines',  'Warning'),
 (N'sales.Invoices',         N'BranchId',       N'org.Branches',        'Error'),
 (N'sales.Invoices',         N'CompanyId',      N'org.Companies',       'Error'),
 (N'sales.Invoices',         N'MemberId',       N'membership.Members',  'Error'),
 (N'access.AccessLogs',      N'BranchId',       N'org.Branches',        'Error'),
 (N'access.AccessLogs',      N'MemberId',       N'membership.Members',  'Warning');
GO

/* ---------- 1) بناء نطاق الفصل (Closure) ---------- */
CREATE PROCEDURE infra.usp_BuildCarveOutScope
    @JobId uniqueidentifier, @SourceTenantId uniqueidentifier
AS
BEGIN
    SET NOCOUNT ON;
    DECLARE @schema sysname, @table sysname, @pred nvarchar(max), @sql nvarchar(max), @n int, @full nvarchar(260);
    DELETE infra.MoveScopeKeys WHERE JobId = @JobId;

    DECLARE c CURSOR LOCAL FAST_FORWARD FOR
        SELECT SchemaName, TableName, ScopePredicate FROM infra.TenantTableCatalog
        WHERE ScopeOrder IS NOT NULL ORDER BY ScopeOrder;
    OPEN c; FETCH NEXT FROM c INTO @schema, @table, @pred;
    WHILE @@FETCH_STATUS = 0
    BEGIN
        SET @full = @schema + N'.' + @table;
        SET @sql = N'INSERT infra.MoveScopeKeys (JobId, TableName, Id)
                     SELECT @JobId, @full, src.Id FROM ' + QUOTENAME(@schema) + N'.' + QUOTENAME(@table) + N' src
                     WHERE src.TenantId = @SourceTenantId AND (' + @pred + N')
                       AND NOT EXISTS (SELECT 1 FROM infra.MoveScopeKeys k WHERE k.JobId = @JobId AND k.TableName = @full AND k.Id = src.Id);
                     SET @n = @@ROWCOUNT;';
        SET @n = 1;
        WHILE @n > 0   -- التكرار حتى الثبات يلتقط السلاسل (PreviousMembershipId ، OriginalInvoiceId)
            EXEC sp_executesql @sql, N'@JobId uniqueidentifier, @SourceTenantId uniqueidentifier, @full nvarchar(260), @n int OUTPUT',
                 @JobId, @SourceTenantId, @full, @n OUTPUT;
        FETCH NEXT FROM c INTO @schema, @table, @pred;
    END
    CLOSE c; DEALLOCATE c;

    SELECT TableName, COUNT(*) AS RowsInScope FROM infra.MoveScopeKeys WHERE JobId = @JobId GROUP BY TableName ORDER BY TableName;
END;
GO

/* ---------- تقرير التعارضات قبل الفصل: بيانات تربط الفروع المنقولة بالباقية ---------- */
CREATE PROCEDURE infra.usp_CarveOutConflictReport
    @JobId uniqueidentifier, @SourceTenantId uniqueidentifier
AS
BEGIN
    SET NOCOUNT ON;
    -- عضويات نشطة مبيعة في فرع باقٍ وتسمح بالدخول لفرع منقول (أو العكس)
    SELECT 'CrossBranchActiveMembership' AS ConflictType, m.Id AS EntityId, m.MemberId, m.SoldAtBranchId, ab.BranchId AS OtherBranchId
      FROM membership.Memberships m
      JOIN membership.MembershipAllowedBranches ab ON ab.TenantId = m.TenantId AND ab.MembershipId = m.Id
     WHERE m.TenantId = @SourceTenantId AND m.Status IN ('Active','Frozen') AND m.IsDeleted = 0
       AND (CASE WHEN EXISTS (SELECT 1 FROM infra.MoveScopeBranches b WHERE b.JobId = @JobId AND b.BranchId = m.SoldAtBranchId) THEN 1 ELSE 0 END)
        <> (CASE WHEN EXISTS (SELECT 1 FROM infra.MoveScopeBranches b WHERE b.JobId = @JobId AND b.BranchId = ab.BranchId)   THEN 1 ELSE 0 END)
    UNION ALL
    -- مستخدمون لهم نطاقات في الجانبين (سيُنسخون ويبقون في المصدر)
    SELECT 'UserInBothSides', u.Id, NULL, NULL, NULL
      FROM [identity].Users u
     WHERE u.TenantId = @SourceTenantId
       AND EXISTS (SELECT 1 FROM infra.MoveScopeKeys k WHERE k.JobId = @JobId AND k.TableName = N'identity.Users' AND k.Id = u.Id)
       AND EXISTS (SELECT 1 FROM [identity].UserRoleAssignments a WHERE a.TenantId = u.TenantId AND a.UserId = u.Id AND a.IsDeleted = 0
                   AND (a.ScopeType = 'Tenant' OR (a.ScopeType = 'Branch' AND NOT EXISTS (SELECT 1 FROM infra.MoveScopeBranches b WHERE b.JobId = @JobId AND b.BranchId = a.ScopeId))))
    UNION ALL
    -- شركة (كيان قانوني) تبقى لها فروع في المصدر: تُكرر في الجهة الجديدة
    SELECT 'CompanySharedBetweenSides', c.Id, NULL, NULL, NULL
      FROM org.Companies c
     WHERE c.TenantId = @SourceTenantId
       AND EXISTS (SELECT 1 FROM infra.MoveScopeKeys k WHERE k.JobId = @JobId AND k.TableName = N'org.Companies' AND k.Id = c.Id)
       AND EXISTS (SELECT 1 FROM org.Branches br WHERE br.TenantId = c.TenantId AND br.CompanyId = c.Id
                   AND NOT EXISTS (SELECT 1 FROM infra.MoveScopeBranches b WHERE b.JobId = @JobId AND b.BranchId = br.Id))
    UNION ALL
    -- أحداث Outbox غير معالجة: يجب أن تكون صفراً قبل القطع
    SELECT 'PendingOutbox', o.Id, NULL, NULL, NULL
      FROM infra.OutboxMessages o WHERE o.TenantId = @SourceTenantId AND o.ProcessedAt IS NULL;
END;
GO

/* ---------- 2) النسخ إلى القاعدة الهدف ---------- */
CREATE PROCEDURE infra.usp_CopyTenantData
    @JobId uniqueidentifier, @SourceTenantId uniqueidentifier, @TargetDb sysname,
    @TargetTenantId uniqueidentifier, @Mode varchar(10)   -- 'Extract' | 'CarveOut'
AS
BEGIN
    SET NOCOUNT ON; SET XACT_ABORT ON;
    IF @Mode NOT IN ('Extract','CarveOut') THROW 50001, 'Mode must be Extract or CarveOut', 1;
    IF @Mode = 'Extract' AND @TargetTenantId <> @SourceTenantId THROW 50002, 'Extract keeps the same TenantId', 1;
    IF @Mode = 'CarveOut' AND @TargetTenantId = @SourceTenantId THROW 50003, 'CarveOut needs a new TenantId', 1;
    IF DB_ID(@TargetDb) IS NULL THROW 50004, 'Target database not found', 1;

    DECLARE @schema sysname, @table sysname, @cls varchar(20), @copyPred nvarchar(max),
            @cols nvarchar(max), @selCols nvarchar(max), @where nvarchar(max), @sql nvarchar(max), @full nvarchar(260), @rows bigint;

    DECLARE c CURSOR LOCAL FAST_FORWARD FOR
        SELECT SchemaName, TableName, MoveClass, CopyPredicate FROM infra.TenantTableCatalog ORDER BY CopyOrder;
    OPEN c; FETCH NEXT FROM c INTO @schema, @table, @cls, @copyPred;
    WHILE @@FETCH_STATUS = 0
    BEGIN
        SET @full = @schema + N'.' + @table;
        -- كل الأعمدة القابلة للكتابة (دون المحسوبة وrowversion)
        SELECT @cols = STRING_AGG(CONVERT(nvarchar(max), QUOTENAME(c.name)), N', ') WITHIN GROUP (ORDER BY c.column_id),
               @selCols = STRING_AGG(CONVERT(nvarchar(max), CASE WHEN c.name = N'TenantId' THEN N'@TargetTenantId' ELSE N'src.' + QUOTENAME(c.name) END), N', ') WITHIN GROUP (ORDER BY c.column_id)
          FROM sys.columns c
         WHERE c.object_id = OBJECT_ID(QUOTENAME(@schema) + N'.' + QUOTENAME(@table))
           AND c.is_computed = 0 AND c.system_type_id <> 189;

        SET @where = N'src.TenantId = @SourceTenantId';
        IF @cls = 'Transient'
            SET @where = @where + N' AND 1 = 0';
        ELSE IF @Mode = 'CarveOut'
            SET @where = @where + CASE WHEN @copyPred IS NOT NULL THEN N' AND (' + @copyPred + N')'
                                       ELSE N' AND EXISTS (SELECT 1 FROM infra.MoveScopeKeys k WHERE k.JobId = @JobId AND k.TableName = @full AND k.Id = src.Id)' END;

        SET @sql = N'INSERT INTO ' + QUOTENAME(@TargetDb) + N'.' + QUOTENAME(@schema) + N'.' + QUOTENAME(@table) + N' (' + @cols + N')
                     SELECT ' + @selCols + N' FROM ' + QUOTENAME(@schema) + N'.' + QUOTENAME(@table) + N' src WHERE ' + @where + N';
                     SET @rows = @@ROWCOUNT;';
        BEGIN TRAN;
            EXEC sp_executesql @sql, N'@JobId uniqueidentifier, @SourceTenantId uniqueidentifier, @TargetTenantId uniqueidentifier, @full nvarchar(260), @rows bigint OUTPUT',
                 @JobId, @SourceTenantId, @TargetTenantId, @full, @rows OUTPUT;
        COMMIT;
        PRINT CONCAT(@full, N': ', @rows, N' rows');
        FETCH NEXT FROM c INTO @schema, @table, @cls, @copyPred;
    END
    CLOSE c; DEALLOCATE c;
END;
GO

/* ---------- 3) التحقق: عدد الصفوف وبصمة المحتوى لكل جدول ---------- */
CREATE PROCEDURE infra.usp_VerifyTenantCopy
    @JobId uniqueidentifier, @SourceTenantId uniqueidentifier, @TargetDb sysname,
    @TargetTenantId uniqueidentifier, @Mode varchar(10)
AS
BEGIN
    SET NOCOUNT ON;
    DECLARE @schema sysname, @table sysname, @cls varchar(20), @copyPred nvarchar(max), @cols nvarchar(max),
            @where nvarchar(max), @sql nvarchar(max), @full nvarchar(260),
            @sr bigint, @tr bigint, @sc int, @tc int;
    DELETE infra.MoveTableChecks WHERE JobId = @JobId;

    DECLARE c CURSOR LOCAL FAST_FORWARD FOR
        SELECT SchemaName, TableName, MoveClass, CopyPredicate FROM infra.TenantTableCatalog WHERE MoveClass <> 'Transient' ORDER BY CopyOrder;
    OPEN c; FETCH NEXT FROM c INTO @schema, @table, @cls, @copyPred;
    WHILE @@FETCH_STATUS = 0
    BEGIN
        SET @full = @schema + N'.' + @table;
        -- البصمة تستثني TenantId (يتغير في الفصل) وrowversion (يُعاد توليده)
        SELECT @cols = STRING_AGG(CONVERT(nvarchar(max), N'src.' + QUOTENAME(c.name)), N', ') WITHIN GROUP (ORDER BY c.column_id)
          FROM sys.columns c
         WHERE c.object_id = OBJECT_ID(QUOTENAME(@schema) + N'.' + QUOTENAME(@table))
           AND c.name <> N'TenantId' AND c.system_type_id <> 189;

        SET @where = N'src.TenantId = @SourceTenantId';
        IF @Mode = 'CarveOut'
            SET @where = @where + CASE WHEN @copyPred IS NOT NULL THEN N' AND (' + @copyPred + N')'
                                       ELSE N' AND EXISTS (SELECT 1 FROM infra.MoveScopeKeys k WHERE k.JobId = @JobId AND k.TableName = @full AND k.Id = src.Id)' END;

        SET @sql = N'SELECT @r = COUNT_BIG(*), @c = CHECKSUM_AGG(BINARY_CHECKSUM(' + @cols + N'))
                     FROM ' + QUOTENAME(@schema) + N'.' + QUOTENAME(@table) + N' src WHERE ' + @where + N';';
        EXEC sp_executesql @sql, N'@JobId uniqueidentifier, @SourceTenantId uniqueidentifier, @full nvarchar(260), @r bigint OUTPUT, @c int OUTPUT',
             @JobId, @SourceTenantId, @full, @sr OUTPUT, @sc OUTPUT;

        SET @sql = N'SELECT @r = COUNT_BIG(*), @c = CHECKSUM_AGG(BINARY_CHECKSUM(' + @cols + N'))
                     FROM ' + QUOTENAME(@TargetDb) + N'.' + QUOTENAME(@schema) + N'.' + QUOTENAME(@table) + N' src WHERE src.TenantId = @TargetTenantId;';
        EXEC sp_executesql @sql, N'@TargetTenantId uniqueidentifier, @r bigint OUTPUT, @c int OUTPUT',
             @TargetTenantId, @tr OUTPUT, @tc OUTPUT;

        INSERT infra.MoveTableChecks (JobId, TableName, SourceRows, TargetRows, SourceChecksum, TargetChecksum)
        VALUES (@JobId, @full, @sr, @tr, @sc, @tc);
        FETCH NEXT FROM c INTO @schema, @table, @cls, @copyPred;
    END
    CLOSE c; DEALLOCATE c;

    SELECT TableName, SourceRows, TargetRows, SourceChecksum, TargetChecksum, IsMatch
      FROM infra.MoveTableChecks WHERE JobId = @JobId ORDER BY TableName;
    IF EXISTS (SELECT 1 FROM infra.MoveTableChecks WHERE JobId = @JobId AND IsMatch = 0)
        THROW 50010, 'Verification failed: at least one table does not match', 1;
END;
GO

/* ---------- 4) فحص المراجع المنطقية بين الوحدات (بعد النقل وليلياً) ---------- */
CREATE PROCEDURE infra.usp_CheckLogicalReferences
    @TenantId uniqueidentifier, @RunId uniqueidentifier
AS
BEGIN
    SET NOCOUNT ON;
    DECLARE @ct nvarchar(260), @cc sysname, @pt nvarchar(260), @sev varchar(10), @sql nvarchar(max), @n bigint;
    DECLARE c CURSOR LOCAL FAST_FORWARD FOR SELECT ChildTable, ChildColumn, ParentTable, Severity FROM infra.LogicalReferences;
    OPEN c; FETCH NEXT FROM c INTO @ct, @cc, @pt, @sev;
    WHILE @@FETCH_STATUS = 0
    BEGIN
        SET @sql = N'SELECT @n = COUNT_BIG(*) FROM ' + QUOTENAME(PARSENAME(@ct,2)) + N'.' + QUOTENAME(PARSENAME(@ct,1)) + N' ch
                     WHERE ch.TenantId = @TenantId AND ch.' + QUOTENAME(@cc) + N' IS NOT NULL
                       AND NOT EXISTS (SELECT 1 FROM ' + QUOTENAME(PARSENAME(@pt,2)) + N'.' + QUOTENAME(PARSENAME(@pt,1)) + N' p
                                       WHERE p.TenantId = ch.TenantId AND p.Id = ch.' + QUOTENAME(@cc) + N');';
        EXEC sp_executesql @sql, N'@TenantId uniqueidentifier, @n bigint OUTPUT', @TenantId, @n OUTPUT;
        IF @n > 0
            INSERT infra.IntegrityFindings (RunId, TenantId, ChildTable, ChildColumn, Severity, OrphanCount)
            VALUES (@RunId, @TenantId, @ct, @cc, @sev, @n);
        FETCH NEXT FROM c INTO @ct, @cc, @pt, @sev;
    END
    CLOSE c; DEALLOCATE c;
    SELECT ChildTable, ChildColumn, Severity, OrphanCount FROM infra.IntegrityFindings WHERE RunId = @RunId;
END;
GO

/* ---------- 5) تطهير جهة من المصدر بعد فترة القبول (دفعات، بترتيب عكسي) ---------- */
CREATE PROCEDURE infra.usp_PurgeTenant
    @TenantId uniqueidentifier, @BatchSize int = 5000, @ConfirmTenantCode varchar(30), @ExpectedTenantCode varchar(30)
AS
BEGIN
    SET NOCOUNT ON;
    IF @ConfirmTenantCode IS NULL OR @ConfirmTenantCode <> @ExpectedTenantCode
        THROW 50020, 'Purge confirmation code does not match', 1;
    DECLARE @schema sysname, @table sysname, @sql nvarchar(max), @n int;
    DECLARE c CURSOR LOCAL FAST_FORWARD FOR
        SELECT SchemaName, TableName FROM infra.TenantTableCatalog ORDER BY CopyOrder DESC;
    OPEN c; FETCH NEXT FROM c INTO @schema, @table;
    WHILE @@FETCH_STATUS = 0
    BEGIN
        -- كسر السلاسل الذاتية أولاً حتى يمكن الحذف على دفعات
        IF @table = N'Memberships'
            UPDATE membership.Memberships SET PreviousMembershipId = NULL WHERE TenantId = @TenantId AND PreviousMembershipId IS NOT NULL;
        -- الإشعارات الدائنة والمدينة قبل الفواتير الأصلية (FK ذاتي) دون تعطيل القيد على بقية الجهات
        IF @table = N'Invoices'
        BEGIN
            SET @n = 1;
            WHILE @n > 0
            BEGIN
                DELETE TOP (@BatchSize) FROM sales.Invoices WHERE TenantId = @TenantId AND OriginalInvoiceId IS NOT NULL;
                SET @n = @@ROWCOUNT;
            END
        END
        SET @sql = N'DELETE TOP (@b) FROM ' + QUOTENAME(@schema) + N'.' + QUOTENAME(@table) + N' WHERE TenantId = @t; SET @n = @@ROWCOUNT;';
        SET @n = 1;
        WHILE @n > 0
            EXEC sp_executesql @sql, N'@b int, @t uniqueidentifier, @n int OUTPUT', @BatchSize, @TenantId, @n OUTPUT;
        FETCH NEXT FROM c INTO @schema, @table;
    END
    CLOSE c; DEALLOCATE c;
END;
GO
