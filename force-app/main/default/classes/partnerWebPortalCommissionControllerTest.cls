// The Commission page of the partner portal, run as a partner like the portal runs it: what the partner is
// owed on the sales they brought, asking for it, and what is refused - another partner's commission, one
// that has already been asked for, and a login with no partner account behind it.
@IsTest
private class partnerWebPortalCommissionControllerTest {

    private static final Date STARTS = Date.newInstance(2026, 1, 1);
    private static final Date ENDS = Date.newInstance(2026, 12, 31);
    private static final Date SIGNED = Date.newInstance(2026, 6, 15);

    private static Id accountOf(User portalUser) {
        return [SELECT Contact.AccountId FROM User WHERE Id = :portalUser.Id].Contact.AccountId;
    }

    /** A priced sale that this channel partner brought, so they are owed commission on it. */
    private static void saleBroughtBy(Id agencyId, String projectName) {
        CommissionTestData.useCatalog();
        Project__c project = CommissionTestData.project(projectName);
        CommissionTestData.insertApproved(project.Id, STARTS, ENDS);
        Opportunity sale = new Opportunity(Name = 'Portal sale ' + projectName,
            StageName = 'Prospecting', CloseDate = SIGNED.addDays(30), Project__c = project.Id,
            Channel_Partner__c = agencyId, Total_Amount_Including_Tax__c = 1000000);
        insert sale;
        sale.SPA_Signed_Date__c = SIGNED;
        update sale;
    }

    @IsTest
    static void aPartnerSeesWhatTheyAreOwed() {
        User partner = PartnerPortalTestUser.create();
        Id agency = accountOf(partner);
        saleBroughtBy(agency, 'Portal One');

        Test.startTest();
        partnerWebPortalCommissionController.CommissionView page;
        System.runAs(partner) {
            page = partnerWebPortalCommissionController.load();
        }
        Test.stopTest();

        System.assert(page.available, 'the page opens for a partner');
        System.assert(!page.rows.isEmpty(), 'their own commission is listed');
        System.assertEquals('Eligible', page.rows[0].status,
            'the partner reads the record\'s own word, so they and Finance say the same thing');
        System.assert(page.rows[0].canClaim, 'and it can be asked for');
        System.assertNotEquals(null, page.totalOwed, 'the total owed is shown');
    }

    @IsTest
    static void askingForACommissionSendsItToFinance() {
        User partner = PartnerPortalTestUser.create();
        saleBroughtBy(accountOf(partner), 'Portal Two');

        Test.startTest();
        partnerWebPortalCommissionController.Result result;
        partnerWebPortalCommissionController.CommissionView after;
        System.runAs(partner) {
            partnerWebPortalCommissionController.CommissionView before =
                partnerWebPortalCommissionController.load();
            result = partnerWebPortalCommissionController.requestClaim(before.rows[0].id);
            after = partnerWebPortalCommissionController.load();
        }
        Test.stopTest();

        System.assert(result.ok, 'the claim was raised: ' + result.message);
        System.assertEquals('Claimed', after.rows[0].status,
            'once asked for, the record says Claimed and so does the portal');
        System.assert(!after.rows[0].canClaim, 'and it cannot be asked for twice');
    }

    @IsTest
    static void aPartnerCannotClaimSomebodyElsesCommission() {
        User partner = PartnerPortalTestUser.create();
        Account other = new Account(Name = 'Another agency',
            RecordTypeId = partnerPortalRegistrationController.partnerRecordTypeId(),
            Document_Id__c = 'test-folder');
        insert other;
        saleBroughtBy(other.Id, 'Portal Three');
        Commission_Claim__c notMine = [SELECT Id FROM Commission_Claim__c
                                       WHERE Payee_Account__c = :other.Id LIMIT 1];

        Test.startTest();
        partnerWebPortalCommissionController.Result result;
        System.runAs(partner) {
            result = partnerWebPortalCommissionController.requestClaim(notMine.Id);
        }
        Test.stopTest();

        System.assert(!result.ok, 'a commission owed to another partner is refused');
        System.assertEquals('Eligible',
            [SELECT Claim_Status__c FROM Commission_Claim__c WHERE Id = :notMine.Id][0].Claim_Status__c,
            'and it is left alone');
    }

    @IsTest
    static void aCommissionSentBackReadsAsRejectedAndCanBeAskedForAgain() {
        User partner = PartnerPortalTestUser.create();
        Id agency = accountOf(partner);
        saleBroughtBy(agency, 'Portal Four');
        Commission_Claim__c claim = [SELECT Id FROM Commission_Claim__c
                                     WHERE Payee_Account__c = :agency LIMIT 1];
        update new Commission_Claim__c(Id = claim.Id, Claim_Status__c = 'Eligible',
            Rejection_Reason__c = 'The unit was cancelled.');

        Test.startTest();
        partnerWebPortalCommissionController.CommissionView page;
        System.runAs(partner) {
            page = partnerWebPortalCommissionController.load();
        }
        Test.stopTest();

        for (partnerWebPortalCommissionController.Row row : page.rows) {
            if (row.id == claim.Id) {
                System.assertEquals('Rejected', row.status, 'the partner is told it came back');
                System.assertEquals('The unit was cancelled.', row.rejectedReason, 'with the reason');
                System.assert(row.canClaim, 'and can ask again once it is dealt with');
            }
        }
    }

    @IsTest
    static void aLoginWithNoPartnerAccountIsToldSo() {
        Test.startTest();
        partnerWebPortalCommissionController.CommissionView page =
            partnerWebPortalCommissionController.load();
        Test.stopTest();
        System.assert(!page.available, 'an internal login has no partner account');
        System.assertNotEquals(null, page.message, 'and the reason is given');
    }
}