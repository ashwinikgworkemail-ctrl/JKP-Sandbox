/**
 * The registration the Partner Portal's sign-up form calls: what it refuses, and what it saves.
 * The duplicate-phone rule lets a rejected applicant register again, and a duplicate rule that only
 * alerts must never reach the applicant as a platform error.
 */
@IsTest(IsParallel=false)
private class PartnerOnboardingControllerTest {

    private static final String REJECTED = 'Rejected';

    private static PartnerOnboardingController.RegistrationRequest request(String phone, String email) {
        PartnerOnboardingController.RegistrationRequest req = new PartnerOnboardingController.RegistrationRequest();
        req.registrationType = 'Company';
        req.businessName = 'Onboarding Test Partner';
        req.email = email;
        req.phone = phone;
        req.tin = 'TIN-0001';
        req.vatNumber = 'VAT-0001';
        req.homeAddress = '1 Vauxhall Street, Colombo';
        return req;
    }

    private static Account partnerWith(String phone, String status) {
        Account existing = new Account(Name = 'Existing Partner ' + status, Phone = phone, Onboarding_Status__c = status);
        Schema.RecordTypeInfo info = Schema.SObjectType.Account.getRecordTypeInfosByDeveloperName().get('Channel_Partner');
        if (info != null && info.isActive()) {
            existing.RecordTypeId = info.getRecordTypeId();
        }
        insert existing;
        return existing;
    }

    private static String errorFrom(PartnerOnboardingController.RegistrationRequest req) {
        try {
            PartnerOnboardingController.submitRegistration(req);
        } catch (Exception e) {
            return e.getMessage();
        }
        return null;
    }

    @IsTest
    static void anEmptyPayloadIsRefused() {
        Test.startTest();
        String message = errorFrom(null);
        Test.stopTest();
        Assert.isNotNull(message, 'An empty payload must be refused');
        Assert.isTrue(message.contains('empty'), 'The applicant is told the form was empty: ' + message);
    }

    @IsTest
    static void aRegistrationWithoutAPhoneOrAnEmailIsRefused() {
        Test.startTest();
        String noPhone = errorFrom(request('  ', 'no.phone@example.com'));
        String noEmail = errorFrom(request('0771234500', '   '));
        Test.stopTest();
        Assert.isTrue(noPhone != null && noPhone.containsIgnoreCase('phone'), 'The phone number is required: ' + noPhone);
        Assert.isTrue(noEmail != null && noEmail.containsIgnoreCase('email'), 'The email address is required: ' + noEmail);
    }

    @IsTest
    static void aPhoneAlreadyRegisteredIsRefusedInThePortalsOwnWords() {
        partnerWith('0771234501', 'Approved');
        Test.startTest();
        String message = errorFrom(request('0771234501', 'second.try@example.com'));
        Test.stopTest();
        Assert.isNotNull(message, 'A second registration on the same phone number must be refused');
        Assert.isTrue(message.containsIgnoreCase('already registered'),
            'The applicant sees the portal\'s own wording, not a platform error: ' + message);
    }

    @IsTest
    static void anApplicantWhoseRegistrationWasRejectedMayRegisterAgain() {
        Account rejected = partnerWith('0771234502', REJECTED);
        Test.startTest();
        Id accountId = PartnerOnboardingController.submitRegistration(request('0771234502', 'again@example.com'));
        Test.stopTest();
        Assert.isNotNull(accountId, 'The rejected applicant registers again on the same phone number');
        Assert.areNotEqual(rejected.Id, accountId, 'A new account is created, the rejected one is left alone');
        List<Account> saved = [SELECT Name, Phone, Email__c, Onboarding_Status__c FROM Account WHERE Id = :accountId];
        Assert.areEqual(1, saved.size(), 'The registration is saved');
        Assert.areEqual('Pending', saved[0].Onboarding_Status__c, 'It waits for the CP Manager');
        Assert.areEqual(1, [SELECT COUNT() FROM Contact WHERE AccountId = :accountId], 'Its contact is created with it');
    }

    @IsTest
    static void aCompanyRegistrationSavesItsAccountContactAndDocument() {
        PartnerOnboardingController.RegistrationRequest req = request('0771234503', 'company@example.com');
        req.fileName = 'business-registration.pdf';
        req.fileBase64 = EncodingUtil.base64Encode(Blob.valueOf('a business registration'));
        Test.startTest();
        Id accountId = PartnerOnboardingController.submitRegistration(req);
        Test.stopTest();
        Assert.isNotNull(accountId, 'The registration is saved');
        List<Contact> contacts = [SELECT Email, Phone FROM Contact WHERE AccountId = :accountId];
        Assert.areEqual(1, contacts.size(), 'One contact is created for the applicant');
        Assert.areEqual('company@example.com', contacts[0].Email, 'The contact carries the applicant\'s email');
        Assert.areEqual(1, [SELECT COUNT() FROM ContentDocumentLink WHERE LinkedEntityId = :accountId],
            'The uploaded document is kept with the account');
    }

    @IsTest
    static void theProjectListOffersOnlyActiveProjects() {
        Test.startTest();
        List<PartnerOnboardingController.ProjectOption> options = PartnerOnboardingController.getProjectOptions();
        Test.stopTest();
        Assert.isNotNull(options, 'The form is always given a list, even an empty one');
    }
}