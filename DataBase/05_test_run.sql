/* =====================================================================
   NadiOne – سلسلة الاختبار الكاملة (تُنفذ بـ sqlcmd باسم sysadmin)
   المتطلبات قبل التشغيل:
     1) CREATE DATABASE NadiOne_Catalog / NadiOne_SA_Shared01 / NadiOne_SA_T_CairoClub / NadiOne_SA_T_NokhbaEast
     2) 02_catalog_db.sql على NadiOne_Catalog
     3) 01_tenant_db.sql ثم 03_tenant_move.sql على كل قاعدة جهات (الثلاث)
     sqlcmd -S . -E -C -I -b -i 05_test_run.sql
   ===================================================================== */
SET NOCOUNT ON;
SET QUOTED_IDENTIFIER ON;
GO
USE master;
IF SUSER_ID(N'nadione_app_login') IS NULL   CREATE LOGIN nadione_app_login   WITH PASSWORD = N'App_Pass#2026x',   CHECK_POLICY = OFF;
IF SUSER_ID(N'nadione_mover_login') IS NULL CREATE LOGIN nadione_mover_login WITH PASSWORD = N'Mover_Pass#2026x', CHECK_POLICY = OFF;
GO
/* ---------- تهيئة كل قاعدة جهات: RLS، المستخدمون، المرجعيات، Change Tracking ---------- */
DECLARE @db sysname, @sql nvarchar(max);
DECLARE dbs CURSOR LOCAL FAST_FORWARD FOR SELECT name FROM sys.databases WHERE name IN (N'NadiOne_SA_Shared01', N'NadiOne_SA_T_CairoClub', N'NadiOne_SA_T_NokhbaEast');
OPEN dbs; FETCH NEXT FROM dbs INTO @db;
WHILE @@FETCH_STATUS = 0
BEGIN
    SET @sql = N'USE ' + QUOTENAME(@db) + N';
      EXEC sec.usp_ApplyTenantPolicy;
      CREATE USER nadione_app_user FOR LOGIN nadione_app_login;     ALTER ROLE nadione_app ADD MEMBER nadione_app_user;
      CREATE USER nadione_mover_user FOR LOGIN nadione_mover_login; ALTER ROLE nadione_tenant_mover ADD MEMBER nadione_mover_user;
      GRANT SELECT, INSERT, UPDATE, DELETE, EXECUTE TO nadione_tenant_mover;
      INSERT ref.Countries VALUES (''SA'',N''السعودية'',''Saudi Arabia'',''SAR'',''+966'',''ZATCA'',0,1),(''EG'',N''مصر'',''Egypt'',''EGP'',''+20'',''ETA'',6,1);
      ALTER DATABASE CURRENT SET CHANGE_TRACKING = ON (CHANGE_RETENTION = 3 DAYS, AUTO_CLEANUP = ON);';
    EXEC (@sql);
    -- CHANGETABLE لا يخضع لـ RLS: يُمنح VIEW CHANGE TRACKING لدور النقل فقط
    SET @sql = N'USE ' + QUOTENAME(@db) + N'; ALTER TABLE membership.Members ENABLE CHANGE_TRACKING;
      GRANT VIEW CHANGE TRACKING ON membership.Members TO nadione_tenant_mover; DENY VIEW CHANGE TRACKING ON membership.Members TO nadione_app;';
    EXEC (@sql);
    FETCH NEXT FROM dbs INTO @db;
END
CLOSE dbs; DEALLOCATE dbs;
GO
USE NadiOne_SA_Shared01;
GO
/* ---------- البيانات التجريبية (المرجعيات أُدرجت أعلاه) ---------- */
EXECUTE AS LOGIN = N'nadione_mover_login';
GO
:r 04_demo_seed.sql
GO
REVERT;
GO
/* ---------- اختبار العزل بحساب التطبيق ---------- */
EXECUTE AS LOGIN = N'nadione_app_login';
SELECT 'T1 no context' AS Test, COUNT(*) AS Members FROM membership.Members;                 -- المتوقع 0
EXEC sp_set_session_context N'TenantId', 'A0000000-0000-0000-0000-00000000000A', @read_only = 1;
SELECT 'T2 tenant A' AS Test, COUNT(*) AS Members FROM membership.Members;                   -- المتوقع 3
BEGIN TRY
    INSERT org.Companies (TenantId, Id, LegalNameAr, CountryCode, CommercialRegNo, TaxNumber, Currency, AddressJson)
    VALUES ('B0000000-0000-0000-0000-00000000000B', NEWID(), N'x', 'EG', '1', '1', 'EGP', N'{}');
    SELECT 'T3 cross-tenant insert' AS Test, 'FAILED: allowed' AS Result;
END TRY BEGIN CATCH SELECT 'T3 cross-tenant insert' AS Test, 'OK: blocked' AS Result; END CATCH;
BEGIN TRY
    DELETE TOP (1) FROM audit.AuditLog;
    SELECT 'T4 audit delete' AS Test, 'FAILED: allowed' AS Result;
END TRY BEGIN CATCH SELECT 'T4 audit delete' AS Test, 'OK: denied' AS Result; END CATCH;
REVERT;
GO
/* ---------- Extract: الجهة B كاملة إلى قاعدة مستقلة ---------- */
EXECUTE AS LOGIN = N'nadione_mover_login';
DECLARE @J uniqueidentifier = '11111111-1111-1111-1111-111111111111', @B uniqueidentifier = 'B0000000-0000-0000-0000-00000000000B';
EXEC infra.usp_CopyTenantData   @J, @B, N'NadiOne_SA_T_CairoClub', @B, 'Extract';
EXEC infra.usp_VerifyTenantCopy @J, @B, N'NadiOne_SA_T_CairoClub', @B, 'Extract';
EXEC NadiOne_SA_T_CairoClub.infra.usp_CheckLogicalReferences @B, '22222222-2222-2222-2222-222222222222';
EXEC infra.usp_PurgeTenant @B, 50, 'cairoclub', 'cairoclub';
SELECT 'T5 B rows left in source' AS Test, COUNT(*) AS Rows FROM sales.Invoices WHERE TenantId = @B;          -- المتوقع 0
SELECT 'T6 A untouched' AS Test, COUNT(*) AS Invoices FROM sales.Invoices WHERE TenantId = 'A0000000-0000-0000-0000-00000000000A'; -- المتوقع 5
REVERT;
GO
/* ---------- CarveOut: الفرعان RUH-02 وDMM-01 من A إلى جهة جديدة C ---------- */
EXECUTE AS LOGIN = N'nadione_mover_login';
DECLARE @J uniqueidentifier = '33333333-3333-3333-3333-333333333333',
        @A uniqueidentifier = 'A0000000-0000-0000-0000-00000000000A',
        @C uniqueidentifier = 'C0000000-0000-0000-0000-00000000000C';
INSERT infra.MoveScopeBranches VALUES (@J, '20000000-0000-0000-0000-0000000000B2'), (@J, '20000000-0000-0000-0000-0000000000B3');
EXEC infra.usp_BuildCarveOutScope     @J, @A;
EXEC infra.usp_CarveOutConflictReport @J, @A;
EXEC infra.usp_CopyTenantData   @J, @A, N'NadiOne_SA_T_NokhbaEast', @C, 'CarveOut';
EXEC infra.usp_VerifyTenantCopy @J, @A, N'NadiOne_SA_T_NokhbaEast', @C, 'CarveOut';
EXEC NadiOne_SA_T_NokhbaEast.infra.usp_CheckLogicalReferences @C, '44444444-4444-4444-4444-444444444444';
REVERT;
GO
