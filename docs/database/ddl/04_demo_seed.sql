/* بيانات تجريبية: جهتان في القاعدة المشتركة. تُنفذ باسم nadione_mover (يتجاوز RLS للتهيئة فقط) */
SET NOCOUNT ON;
/* يُستدعى من 05_test_run.sql (الذي يزرع ref.Countries أولاً) */
SET QUOTED_IDENTIFIER ON;
SET ANSI_NULLS ON;
DECLARE @A uniqueidentifier = 'A0000000-0000-0000-0000-00000000000A',
        @B uniqueidentifier = 'B0000000-0000-0000-0000-00000000000B';
DECLARE @CoX uniqueidentifier = '10000000-0000-0000-0000-0000000000C1', @CoY uniqueidentifier = '10000000-0000-0000-0000-0000000000C2',
        @CoB uniqueidentifier = '10000000-0000-0000-0000-0000000000C3';
DECLARE @X1 uniqueidentifier = '20000000-0000-0000-0000-0000000000B1', @X2 uniqueidentifier = '20000000-0000-0000-0000-0000000000B2',
        @Y1 uniqueidentifier = '20000000-0000-0000-0000-0000000000B3', @B1 uniqueidentifier = '20000000-0000-0000-0000-0000000000B4';


INSERT org.Companies (TenantId, Id, LegalNameAr, CountryCode, CommercialRegNo, TaxNumber, Currency, AddressJson) VALUES
 (@A,@CoX,N'شركة النخبة للياقة','SA','1010000001','300000000000003','SAR',N'{"city":"Riyadh"}'),
 (@A,@CoY,N'شركة النخبة الشرقية','SA','2050000002','300000000000013','SAR',N'{"city":"Dammam"}'),
 (@B,@CoB,N'نادي القاهرة الرياضي','EG','12345','123456789','EGP',N'{"city":"Cairo"}');
INSERT org.Branches (TenantId, Id, CompanyId, Code, NameAr, TimeZone, GenderPolicy, Capacity, Status) VALUES
 (@A,@X1,@CoX,'RUH-01',N'الرياض - العليا','Asia/Riyadh','Male',300,'Active'),
 (@A,@X2,@CoX,'RUH-02',N'الرياض - النرجس','Asia/Riyadh','Female',200,'Active'),
 (@A,@Y1,@CoY,'DMM-01',N'الدمام','Asia/Riyadh','Mixed',250,'Active'),
 (@B,@B1,@CoB,'CAI-01',N'القاهرة - مدينة نصر','Africa/Cairo','Mixed',400,'Active');

-- أدوار ومستخدمون
DECLARE @RoleOwnerA uniqueidentifier = NEWID(), @RoleMgrA uniqueidentifier = NEWID(), @RoleAccA uniqueidentifier = NEWID(), @RoleCustomA uniqueidentifier = NEWID(),
        @RoleOwnerB uniqueidentifier = NEWID();
INSERT [identity].Roles (TenantId, Id, Code, NameAr, IsSystem) VALUES
 (@A,@RoleOwnerA,'TenantOwner',N'مالك الجهة',1),(@A,@RoleMgrA,'BranchManager',N'مدير فرع',1),(@A,@RoleAccA,'Accountant',N'محاسب',1),
 (@A,@RoleCustomA,'NightShift',N'وردية ليلية',0),(@B,@RoleOwnerB,'TenantOwner',N'مالك الجهة',1);
DECLARE @UOwner uniqueidentifier = NEWID(), @UMgrX2 uniqueidentifier = NEWID(), @UMgrBoth uniqueidentifier = NEWID(), @UAccY uniqueidentifier = NEWID(),
        @UNight uniqueidentifier = NEWID(), @UOwnerB uniqueidentifier = NEWID();
INSERT [identity].Users (TenantId, Id, FullNameAr, Email, Status, PreferredLanguage, PasswordHash) VALUES
 (@A,@UOwner,N'مالك النخبة','owner@nokhba.sa','Active','ar','$argon2id$v=19$demo'),
 (@A,@UMgrX2,N'مديرة النرجس','x2@nokhba.sa','Active','ar','$argon2id$v=19$demo'),
 (@A,@UMgrBoth,N'مدير الرياض','ruh@nokhba.sa','Active','ar','$argon2id$v=19$demo'),
 (@A,@UAccY,N'محاسب الشرقية','acc@nokhba.sa','Active','ar','$argon2id$v=19$demo'),
 (@A,@UNight,N'موظف ليلي','night@nokhba.sa','Active','ar','$argon2id$v=19$demo'),
 (@B,@UOwnerB,N'مالك نادي القاهرة','owner@cairoclub.eg','Active','ar','$argon2id$v=19$demo');
INSERT [identity].UserRoleAssignments (TenantId, Id, UserId, RoleId, ScopeType, ScopeId) VALUES
 (@A,NEWID(),@UOwner,@RoleOwnerA,'Tenant',NULL),
 (@A,NEWID(),@UMgrX2,@RoleMgrA,'Branch',@X2),
 (@A,NEWID(),@UMgrBoth,@RoleMgrA,'Branch',@X1),
 (@A,NEWID(),@UMgrBoth,@RoleMgrA,'Branch',@X2),
 (@A,NEWID(),@UAccY,@RoleAccA,'Company',@CoY),
 (@A,NEWID(),@UNight,@RoleCustomA,'Branch',@Y1),
 (@B,NEWID(),@UOwnerB,@RoleOwnerB,'Tenant',NULL);

-- أنواع العضويات
DECLARE @MT_All uniqueidentifier = NEWID(), @MT_X uniqueidentifier = NEWID(), @MT_B uniqueidentifier = NEWID();
INSERT membership.MembershipTypes (TenantId, Id, NameAr, Kind, DurationValue, DurationUnit, Price, TaxCategory, BranchScope) VALUES
 (@A,@MT_All,N'بلاتيني - كل الفروع','TimeBased',12,'Month',4800,'Standard','All'),
 (@A,@MT_X,N'شهري - الرياض','TimeBased',1,'Month',450,'Standard','List'),
 (@B,@MT_B,N'سنوي','TimeBased',12,'Month',12000,'Standard','All');
INSERT membership.MembershipTypeBranches VALUES (@A,@MT_X,@X1),(@A,@MT_X,@X2);

-- مشتركون
DECLARE @M1 uniqueidentifier = NEWID(), @M2 uniqueidentifier = NEWID(), @M3 uniqueidentifier = NEWID(), @MB uniqueidentifier = NEWID();
INSERT membership.Members (TenantId, Id, MemberNo, FirstNameAr, LastNameAr, IdentityTypeCode, IdentityNoEnc, IdentityNoHash, Gender, BirthDate, Phone, HomeBranchId, Status, Source) VALUES
 (@A,@M1,'A-000001',N'خالد',N'العتيبي','SA_NATIONAL_ID',0x01,HASHBYTES('SHA2_256','1000000001'),'M','1990-01-01','+966500000001',@X1,'Active','WalkIn'),
 (@A,@M2,'A-000002',N'نورة',N'القحطاني','SA_NATIONAL_ID',0x02,HASHBYTES('SHA2_256','1000000002'),'F','1994-05-05','+966500000002',@X2,'Active','App'),
 (@A,@M3,'A-000003',N'فهد',N'الدوسري','SA_IQAMA',0x03,HASHBYTES('SHA2_256','2000000003'),'M','1988-03-03','+966500000003',@Y1,'Active','WalkIn'),
 (@B,@MB,'B-000001',N'أحمد',N'حسن','EG_NATIONAL_ID',0x04,HASHBYTES('SHA2_256','29001010101010'),'M','1990-01-01','+201000000001',@B1,'Active','WalkIn');

-- فواتير وسطور
DECLARE @EgsX1 uniqueidentifier = NEWID(), @EgsX2 uniqueidentifier = NEWID(), @EgsY1 uniqueidentifier = NEWID(), @EgsB1 uniqueidentifier = NEWID();
DECLARE @I1 uniqueidentifier = NEWID(), @I2old uniqueidentifier = NEWID(), @I2 uniqueidentifier = NEWID(), @I3 uniqueidentifier = NEWID(), @ICN uniqueidentifier = NEWID(), @IB uniqueidentifier = NEWID();
INSERT sales.Invoices (TenantId, Id, CompanyId, BranchId, EInvoiceUnitId, MemberId, DocType, InvoiceKind, Number, IssueDateTime, OriginalInvoiceId, Currency, Subtotal, TaxTotal, Total, EInvoiceStatus, IcvCounter) VALUES
 (@A,@I1,   @CoX,@X1,@EgsX1,@M1,'Invoice','Simplified','X1-INV-1','2026-11-02',NULL,'SAR',4800,720,5520,'Accepted',1),
 (@A,@I2old,@CoX,@X1,@EgsX1,@M2,'Invoice','Simplified','X1-INV-2','2026-10-01',NULL,'SAR',450,67.5,517.5,'Accepted',2),
 (@A,@I2,   @CoX,@X2,@EgsX2,@M2,'Invoice','Simplified','X2-INV-1','2026-11-01',NULL,'SAR',450,67.5,517.5,'Accepted',1),
 (@A,@ICN,  @CoX,@X2,@EgsX2,@M2,'CreditNote','Simplified','X2-CN-1','2026-11-03',@I2,'SAR',100,15,115,'Accepted',2),
 (@A,@I3,   @CoY,@Y1,@EgsY1,@M3,'Invoice','Simplified','Y1-INV-1','2026-11-05',NULL,'SAR',4800,720,5520,'Accepted',1),
 (@B,@IB,   @CoB,@B1,@EgsB1,@MB,'Invoice','Simplified','B1-INV-1','2026-11-06',NULL,'EGP',12000,1680,13680,'Accepted',NULL);
DECLARE @L1 uniqueidentifier = NEWID(), @L2old uniqueidentifier = NEWID(), @L2 uniqueidentifier = NEWID(), @L3 uniqueidentifier = NEWID(), @LB uniqueidentifier = NEWID();
INSERT sales.InvoiceLines (TenantId, Id, InvoiceId, LineNumber, ItemType, Description, Qty, UnitPrice, TaxRate, TaxAmount, LineTotal) VALUES
 (@A,@L1,@I1,1,'Membership',N'بلاتيني',1,4800,15,720,5520),
 (@A,@L2old,@I2old,1,'Membership',N'شهري',1,450,15,67.5,517.5),
 (@A,@L2,@I2,1,'Membership',N'شهري تجديد',1,450,15,67.5,517.5),
 (@A,NEWID(),@ICN,1,'Fee',N'استرداد جزئي',1,100,15,15,115),
 (@A,@L3,@I3,1,'Membership',N'بلاتيني',1,4800,15,720,5520),
 (@B,@LB,@IB,1,'Membership',N'سنوي',1,12000,14,1680,13680);

-- عضويات: M1 مبيعة في X1 وتسمح بـ X1 وX2 (تعارض عند فصل X2)، M2 تجديد في X2 سابقتها في X1 (سلسلة)
DECLARE @S1 uniqueidentifier = NEWID(), @S2old uniqueidentifier = NEWID(), @S2 uniqueidentifier = NEWID(), @S3 uniqueidentifier = NEWID(), @SB uniqueidentifier = NEWID();
INSERT membership.Memberships (TenantId, Id, MemberId, MembershipTypeId, SoldAtBranchId, TermsSnapshot, StartDate, EndDate, FreezeDaysLeft, FreezeTimesLeft, Status, InvoiceLineId, PreviousMembershipId) VALUES
 (@A,@S1,@M1,@MT_All,@X1,N'{}','2026-11-02','2027-11-01',30,2,'Active',@L1,NULL),
 (@A,@S2old,@M2,@MT_X,@X1,N'{}','2026-10-01','2026-10-31',0,0,'Expired',@L2old,NULL),
 (@A,@S2,@M2,@MT_X,@X2,N'{}','2026-11-01','2026-11-30',0,0,'Active',@L2,@S2old),
 (@A,@S3,@M3,@MT_All,@Y1,N'{}','2026-11-05','2027-11-04',30,2,'Active',@L3,NULL),
 (@B,@SB,@MB,@MT_B,@B1,N'{}','2026-11-06','2027-11-05',30,2,'Active',@LB,NULL);
INSERT membership.MembershipAllowedBranches VALUES (@A,@S1,@X1),(@A,@S1,@X2),(@A,@S1,@Y1),(@A,@S2,@X2),(@A,@S2old,@X1),(@A,@S3,@X1),(@A,@S3,@X2),(@A,@S3,@Y1),(@B,@SB,@B1);

-- سجلات دخول على عدة أقسام شهرية وسجل تدقيق
INSERT access.AccessLogs (TenantId, Id, OccurredAt, BranchId, MemberId, MembershipId, Direction, Result)
SELECT t.T, NEWID(), DATEADD(DAY, n.n, '2026-10-15'), t.Br, t.M, t.S, 'In', 'Granted'
FROM (VALUES (@A,@X1,@M1,@S1),(@A,@X2,@M2,@S2),(@A,@X2,@M1,@S1),(@A,@Y1,@M3,@S3),(@B,@B1,@MB,@SB)) t(T,Br,M,S)
CROSS JOIN (SELECT TOP (60) ROW_NUMBER() OVER (ORDER BY (SELECT NULL)) AS n FROM sys.all_objects) n;
INSERT audit.AuditLog (TenantId, Id, OccurredAt, BranchId, ActorId, ActorType, Action, EntityType, EntityId, RowHash)
SELECT TenantId, NEWID(), OccurredAt, BranchId, NULL, 'System', 'access.granted', 'AccessLog', Id, HASHBYTES('SHA2_256', CONVERT(varchar(36), Id))
FROM access.AccessLogs WHERE DAY(OccurredAt) = 1;

-- تسلسلات
INSERT core.NumberSequences (TenantId, SequenceKey, ScopeId, Prefix, NextValue) VALUES
 (@A,'MemberNo',@A,'A-',4),(@A,'INV:Invoice',@EgsX1,'X1-INV-',3),(@A,'INV:Invoice',@EgsX2,'X2-INV-',2),(@A,'INV:CreditNote',@EgsX2,'X2-CN-',2),
 (@A,'INV:Invoice',@EgsY1,'Y1-INV-',2),(@B,'MemberNo',@B,'B-',2),(@B,'INV:Invoice',@EgsB1,'B1-INV-',2);
-- Outbox معالج بالكامل
INSERT infra.OutboxMessages (TenantId, Id, OccurredAt, EventType, PayloadJson, ProcessedAt) VALUES
 (@A,NEWID(),SYSUTCDATETIME(),'InvoiceIssued',N'{}',SYSUTCDATETIME()),(@B,NEWID(),SYSUTCDATETIME(),'InvoiceIssued',N'{}',SYSUTCDATETIME());
PRINT 'seed done';
