/**
 * SW 07.4 / 07.5 / 11.2 / 11.5 / 11.7: a document email sent to the customer leaves a sent EmailMessage on the
 * booking, and sending the offer letter marks it as sent.
 */
@IsTest
private class DocGenDeliveryLogTest {

    @TestSetup
    static void createABooking() {
        Id customerType = Schema.SObjectType.Account.getRecordTypeInfosByDeveloperName().get('Customer').getRecordTypeId();
        Account buyer = new Account(Name = 'Email Log Buyer', RecordTypeId = customerType);
        insert buyer;
        insert new Opportunity(Name = 'Email Log Booking', AccountId = buyer.Id,
            StageName = 'Offer Letter and Deposit Collection', CloseDate = Date.today().addMonths(3));
    }

    @IsTest
    static void aSentDocumentEmailIsLoggedOnTheBooking() {
        Opportunity booking = [SELECT Id FROM Opportunity LIMIT 1];

        Test.startTest();
        DocGenDelivery.logSentEmail(booking.Id, 'buyer@example.com', 'JKP', 'Offer Letter - Tower A, Unit 1201',
            '<p>Please find attached your Offer Letter.</p>', 'Please find attached your Offer Letter.', 'Offer Letter.pdf');
        Test.stopTest();

        List<EmailMessage> logged = [SELECT ToAddress, Subject, Status, Incoming, TextBody, MessageDate
                                     FROM EmailMessage WHERE RelatedToId = :booking.Id];
        Assert.areEqual(1, logged.size(), 'The email is kept on the booking');
        Assert.areEqual('buyer@example.com', logged[0].ToAddress, 'It names the recipient');
        Assert.areEqual('Offer Letter - Tower A, Unit 1201', logged[0].Subject, 'It keeps the subject');
        Assert.areEqual('3', logged[0].Status, 'It is logged as sent');
        Assert.isFalse(logged[0].Incoming, 'It is an outgoing email');
        Assert.isNotNull(logged[0].MessageDate, 'It records when it went');
        Assert.isTrue(logged[0].TextBody.contains('Offer Letter.pdf'), 'It names the attached document');
    }

    @IsTest
    static void aFailedLogNeverFailsTheSend() {
        Test.startTest();
        // No booking and no recipient: the insert fails inside, and the caller carries on.
        DocGenDelivery.logSentEmail(null, null, null, null, null, null, 'x.pdf');
        Test.stopTest();
        Assert.isTrue(true, 'No exception reached the caller');
    }

    @IsTest
    static void sendingTheOfferLetterMarksItSent() {
        Opportunity booking = [SELECT Id FROM Opportunity LIMIT 1];

        Test.startTest();
        DocGenDelivery.markOfferLetterSent(booking.Id);
        Test.stopTest();

        Opportunity after = [SELECT Offer_Letter_Sent__c, Offer_Letter_Sent_Date__c FROM Opportunity WHERE Id = :booking.Id];
        Assert.isTrue(after.Offer_Letter_Sent__c, 'Offer Letter Sent? is ticked');
        Assert.areEqual(Date.today(), after.Offer_Letter_Sent_Date__c, 'The send date is stamped');
    }
}