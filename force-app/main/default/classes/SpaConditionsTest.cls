/**
 * BRD SW 18 / DOA 03.5: conditional SPA documents are asked for only when the condition ticked on the customer's
 * account (SPA Conditions, a multi-select picklist) says they apply. Several conditions can apply at once.
 */
@IsTest
private class SpaConditionsTest {

    private static final String DUAL = 'Dual Citizenship Certificate (if dual citizen)';
    private static final String POA = 'Power of Attorney (if applicable)';

    @TestSetup
    static void setup() {
        Document_Master__c master = new Document_Master__c(Name = SpaDocumentChecklist.MASTER_NAME + ' - Individual', Buyer_Type__c = 'Individual');
        insert master;
        insert new List<Document_category__c>{
            new Document_category__c(Name = 'Offer Form', Document_Master__c = master.Id, Mandatory__c = true, Sort_Order__c = 1),
            new Document_category__c(Name = DUAL, Document_Master__c = master.Id, Mandatory__c = true, Sort_Order__c = 2,
                Condition_Field__c = 'SPA_Conditions__c: Dual Citizen'),
            new Document_category__c(Name = POA, Document_Master__c = master.Id, Mandatory__c = true, Sort_Order__c = 3,
                Condition_Field__c = 'SPA_Conditions__c : signing through power of attorney'),
            new Document_category__c(Name = 'Stale condition', Document_Master__c = master.Id, Mandatory__c = true, Sort_Order__c = 4,
                Condition_Field__c = 'No_Such_Field__c: Anything')
        };
        insert new Account(Name = 'Conditions Customer', Customer_Type__c = 'Individual');
    }

    private static Set<String> itemsFor(Account acc) {
        Set<String> names = new Set<String>();
        for (SpaDocumentChecklist.Item i : SpaDocumentChecklist.forAccounts(new Set<Id>{ acc.Id }).get(acc.Id).items) {
            names.add(i.name);
        }
        return names;
    }

    private static Account customer(String conditions) {
        Account acc = [SELECT Id FROM Account WHERE Name = 'Conditions Customer'];
        acc.SPA_Conditions__c = conditions;
        update acc;
        return acc;
    }

    @IsTest
    static void noConditionTickedAsksOnlyForTheEverydayDocuments() {
        Set<String> items = itemsFor(customer(null));
        Assert.areEqual(new Set<String>{ 'Offer Form' }, items, 'Conditional items stay off the list, a stale condition too.');
    }

    @IsTest
    static void twoConditionsTickedAskForBothDocuments() {
        Set<String> items = itemsFor(customer('Dual Citizen;Signing through Power of Attorney'));
        Assert.isTrue(items.contains(DUAL) && items.contains(POA), String.valueOf(items));
        Assert.isFalse(items.contains('Stale condition'));
    }

    @IsTest
    static void oneConditionTickedAsksOnlyForItsDocument() {
        Set<String> items = itemsFor(customer('Signing through Power of Attorney'));
        Assert.isTrue(items.contains(POA), 'Matched without regard to case or spaces.');
        Assert.isFalse(items.contains(DUAL));
    }

    @IsTest
    static void aCheckboxConditionStillWorks() {
        Account acc = new Account(Name = 'Box');
        Set<String> usable = new Set<String>{ 'IsDeleted', 'SPA_Conditions__c' };
        Assert.isFalse(SpaDocumentChecklist.conditionMet(acc, 'IsDeleted', usable));
        Assert.isFalse(SpaDocumentChecklist.conditionMet(acc, 'SPA_Conditions__c: ', usable), 'A condition without a value never applies.');
        Assert.isFalse(SpaDocumentChecklist.conditionMet(acc, 'Other__c', usable), 'Unknown field.');
        Assert.areEqual('SPA_Conditions__c', SpaDocumentChecklist.conditionField(' SPA_Conditions__c : Dual Citizen '));
    }
}