/**
 * The new buyer wizard's declarations: a tick is saved at once and the checklist it leads to comes
 * straight back, so the extra document can be uploaded on the same step.
 */
@IsTest
private class DOANewBuyerControllerTest {

    private static Case raise() {
        Document_Master__c master = new Document_Master__c(
            Name = 'Deed of Assignment - Individual',
            Case_Type__c = 'Deed of Assignment',
            Buyer_Type__c = 'Individual'
        );
        insert master;
        insert new List<Document_category__c>{
            new Document_category__c(Name = 'DOA Request Letter', Document_Master__c = master.Id,
                                     Mandatory__c = true, Sort_Order__c = 1),
            new Document_category__c(Name = 'Dual Citizenship Certification', Document_Master__c = master.Id,
                                     Mandatory__c = true, Sort_Order__c = 2,
                                     Condition_Field__c = 'Is_Dual_Citizen__c')
        };
        Case record = new Case(
            Subject = 'DOA declarations',
            Type = 'Deed of Assignment',
            Status = 'New',
            New_Buyer_Type__c = 'Individual',
            Amount_Settlement_Type__c = 'On Date DOA'
        );
        insert record;
        return record;
    }

    private static Set<String> names(DOANewBuyerController.WizardView view) {
        Set<String> found = new Set<String>();
        for (DOANewBuyerController.DocumentRow row : view.documents) {
            found.add(row.name);
        }
        return found;
    }

    @IsTest
    static void tickingADeclarationSavesItAndAddsItsDocument() {
        Case record = raise();
        System.assert(!names(DOANewBuyerController.getDocumentStatus(record.Id))
            .contains('Dual Citizenship Certification'), 'Not asked for before the tick.');

        Test.startTest();
        DOANewBuyerController.WizardView view =
            DOANewBuyerController.saveDeclaration(record.Id, 'Is_Dual_Citizen__c', true);
        Test.stopTest();

        System.assert([SELECT Is_Dual_Citizen__c FROM Case WHERE Id = :record.Id].Is_Dual_Citizen__c,
            'The tick is on the case straight away.');
        System.assert(names(view).contains('Dual Citizenship Certification'), 'The tick adds the document.');
        System.assert(view.missingDocuments.contains('Dual Citizenship Certification'),
            'And it is required until a file is in it.');
    }

    @IsTest
    static void onlyTheDeclarationFieldsCanBeWritten() {
        Case record = raise();
        try {
            DOANewBuyerController.saveDeclaration(record.Id, 'Status', true);
            System.assert(false, 'Any other field is refused.');
        } catch (AuraHandledException expected) {
            System.assert(expected.getMessage().contains('not one of the declarations'), expected.getMessage());
        }
    }
}