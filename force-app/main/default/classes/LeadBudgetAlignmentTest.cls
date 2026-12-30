@isTest
private class LeadBudgetAlignmentTest {
    private static Integer leadCount = 0;

    private class SharePointMock implements HttpCalloutMock {
        public HttpResponse respond(HttpRequest request) {
            HttpResponse response = new HttpResponse();
            response.setHeader('Content-Type', 'application/json');
            response.setStatusCode(503);
            response.setBody('{"error":{"code":"serviceNotAvailable"}}');
            return response;
        }
    }

    private static Id newProject(String name) {
        SharePointService.testDriveId = 'test-drive';
        Test.setMock(HttpCalloutMock.class, new SharePointMock());
        Project__c project = TestRecordDefaults.project(name, true);
        insert project;
        return project.Id;
    }

    private static Lead newLead(String name, String phone, Id projectId) {
        leadCount++;
        return new Lead(
            LastName = name,
            Company = name + ' Holdings ' + leadCount,
            Phone = phone,
            Email = 'budget-buyer' + leadCount + '@lead-budget-test.example.com',
            CurrencyIsoCode = 'LKR',
            Project__c = projectId,
            Status = 'New',
            LeadSource = 'Manual',
            Lead_Sub_Source__c = 'Others'
        );
    }

    @isTest
    static void calculatesBudgetAlignmentForSelectedProjectAndUnitType() {
        System.assertEquals('Below Project Budget', LeadLogicController.budgetAlignmentFor('Below LKR 49Mn', 49000000));
        System.assertEquals('Matching Budget', LeadLogicController.budgetAlignmentFor('LKR 49Mn - LKR 60Mn', 49000000));
        System.assertEquals('Below Project Budget', LeadLogicController.budgetAlignmentFor('LKR 49Mn - LKR 60Mn', 60000000));
        System.assertEquals('Matching Budget', LeadLogicController.budgetAlignmentFor('LKR 60Mn - LKR 80Mn', 60000000));
        System.assertEquals('Below Project Budget', LeadLogicController.budgetAlignmentFor('LKR 60Mn - LKR 80Mn', 80000000));
        System.assertEquals('Matching Budget', LeadLogicController.budgetAlignmentFor('LKR 80Mn - LKR 100Mn', 100000000));
        System.assertEquals('Slightly Above Budget', LeadLogicController.budgetAlignmentFor('Above LKR 100Mn', 100000000));
        System.assertEquals('Matching Budget', LeadLogicController.budgetAlignmentFor('Above LKR 100Mn', 100000001));
        Id projectId = newProject('Budget Alignment Project');
        Id otherProjectId = newProject('Other Budget Alignment Project');
        insert new List<Project_Configuration__c>{
            new Project_Configuration__c(Project__c = projectId, Unit_Type__c = '1 BR', Starting_Price__c = 55000000, CurrencyIsoCode = 'LKR'),
            new Project_Configuration__c(Project__c = projectId, Unit_Type__c = '2 BR', Starting_Price__c = 80000000, CurrencyIsoCode = 'LKR'),
            new Project_Configuration__c(Project__c = projectId, Unit_Type__c = '3 BR', Starting_Price__c = 100000000, CurrencyIsoCode = 'LKR'),
            new Project_Configuration__c(Project__c = projectId, Unit_Type__c = '4 BR', Starting_Price__c = 50000000, CurrencyIsoCode = 'LKR'),
            new Project_Configuration__c(Project__c = otherProjectId, Unit_Type__c = '1 BR', Starting_Price__c = 65000000, CurrencyIsoCode = 'LKR')
        };

        Lead below = newLead('Below Price Buyer', '0771234561', projectId);
        below.Budget_Range__c = 'Below LKR 49Mn';
        below.Unit_Type__c = '4 BR';
        Lead matching = newLead('Matching Price Buyer', '0771234562', projectId);
        matching.Budget_Range__c = 'LKR 49Mn - LKR 60Mn';
        matching.Unit_Type__c = '1 BR';
        Lead above = newLead('Above Price Buyer', '0771234563', projectId);
        above.Budget_Range__c = 'LKR 60Mn - LKR 80Mn';
        above.Unit_Type__c = '1 BR';
        Lead highRange = newLead('High Range Buyer', '0771234564', projectId);
        highRange.Budget_Range__c = 'LKR 80Mn - LKR 100Mn';
        highRange.Unit_Type__c = '2 BR';
        Lead above100 = newLead('Above 100 Buyer', '0771234565', projectId);
        above100.Budget_Range__c = 'Above LKR 100Mn';
        above100.Unit_Type__c = '3 BR';
        Lead noConfiguration = newLead('No Configuration Buyer', '0771234566', projectId);
        noConfiguration.Budget_Range__c = 'LKR 49Mn - LKR 60Mn';
        noConfiguration.Unit_Type__c = 'Studio';
        List<Lead> leads = new List<Lead>{ below, matching, above, highRange, above100, noConfiguration };
        LeadTriggerHandler.beforeInsertUpdate(leads, null, true, false);
        System.assertEquals('Below Project Budget', below.Budget_Aligned__c);
        System.assertEquals('Matching Budget', matching.Budget_Aligned__c);
        System.assertEquals('Slightly Above Budget', above.Budget_Aligned__c);
        System.assertEquals('Matching Budget', highRange.Budget_Aligned__c);
        System.assertEquals('Slightly Above Budget', above100.Budget_Aligned__c);
        System.assertEquals('Below Project Budget', noConfiguration.Budget_Aligned__c);
        insert leads;

        Set<Id> leadIds = new Set<Id>{ below.Id, matching.Id, above.Id, highRange.Id, above100.Id, noConfiguration.Id };
        Map<Id, Lead> savedLeads = new Map<Id, Lead>([
            SELECT Budget_Aligned__c
            FROM Lead
            WHERE Id IN :leadIds
        ]);
        System.assertEquals('Below Project Budget', savedLeads.get(below.Id).Budget_Aligned__c,
            'A price above 49Mn is above the range below 49Mn');
        System.assertEquals('Matching Budget', savedLeads.get(matching.Id).Budget_Aligned__c);
        System.assertEquals('Slightly Above Budget', savedLeads.get(above.Id).Budget_Aligned__c);
        System.assertEquals('Matching Budget', savedLeads.get(highRange.Id).Budget_Aligned__c,
            'The 80Mn lower boundary is included');
        System.assertEquals('Slightly Above Budget', savedLeads.get(above100.Id).Budget_Aligned__c,
            'The range above 100Mn excludes 100Mn');
        System.assertEquals('Below Project Budget', savedLeads.get(noConfiguration.Id).Budget_Aligned__c,
            'A project without a configuration for the selected unit type is below budget');

        matching.Project__c = otherProjectId;
        update matching;
        System.assertEquals('Below Project Budget',
            [SELECT Budget_Aligned__c FROM Lead WHERE Id = :matching.Id].Budget_Aligned__c,
            'The same unit type uses the price for the selected project');

        matching.Budget_Range__c = 'LKR 60Mn - LKR 80Mn';
        update matching;
        System.assertEquals('Matching Budget',
            [SELECT Budget_Aligned__c FROM Lead WHERE Id = :matching.Id].Budget_Aligned__c);

        matching.Project__c = projectId;
        matching.Unit_Type__c = '2 BR';
        matching.Budget_Range__c = 'LKR 80Mn - LKR 100Mn';
        update matching;
        System.assertEquals('Matching Budget',
            [SELECT Budget_Aligned__c FROM Lead WHERE Id = :matching.Id].Budget_Aligned__c,
            'Changing the unit type recalculates against that unit type');

        matching.Unit_Type__c = '1 BR';
        matching.Budget_Range__c = 'LKR 80Mn - LKR 100Mn';
        update matching;
        System.assertEquals('Slightly Above Budget',
            [SELECT Budget_Aligned__c FROM Lead WHERE Id = :matching.Id].Budget_Aligned__c,
            'A price below the selected range is slightly above budget');

        matching.Budget_Range__c = null;
        update matching;
        System.assertEquals(null,
            [SELECT Budget_Aligned__c FROM Lead WHERE Id = :matching.Id].Budget_Aligned__c,
            'Clearing a source input clears the previously calculated value');
    }

    @isTest
    static void digitalMetaLeadsRequireBudgetAndUnitType() {
        Id projectId = newProject('Digital Meta Budget Project');
        Lead manualLead = newLead('Manual Budget Buyer', '0771234570', projectId);
        manualLead.Budget_Aligned__c = 'Matching Budget';
        insert manualLead;
        System.assertEquals('Matching Budget',
            [SELECT Budget_Aligned__c FROM Lead WHERE Id = :manualLead.Id].Budget_Aligned__c,
            'Other lead sources can retain their manually selected value when calculation inputs are absent');

        Lead noBudget = newLead('Missing Budget Buyer', '0771234571', projectId);
        noBudget.LeadSource = 'Digital';
        noBudget.Lead_Sub_Source__c = 'Meta Lead Ads';
        noBudget.Unit_Type__c = '1 BR';
        Lead noUnitType = newLead('Missing Unit Buyer', '0771234572', projectId);
        noUnitType.LeadSource = 'Digital';
        noUnitType.Lead_Sub_Source__c = 'Meta Form Ads';
        noUnitType.Budget_Range__c = 'LKR 49Mn - LKR 60Mn';

        Database.SaveResult[] results = Database.insert(new List<Lead>{ noBudget, noUnitType }, false);
        System.assert(!results[0].isSuccess(), 'Digital Meta leads must include a budget range');
        System.assert(results[0].getErrors()[0].getMessage().contains('Budget Range'));
        System.assert(!results[1].isSuccess(), 'Digital Meta leads must include a unit type');
        System.assert(results[1].getErrors()[0].getMessage().contains('Unit Type'));
    }
}