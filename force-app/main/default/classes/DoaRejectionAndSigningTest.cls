/**
 * Two Deed of Assignment defects QA found on 2026-12-28, proved without emailing anybody:
 *
 *   1. A Finance / CFO rejection could be saved with no comment (BRD DOA 06.4 and D-4 forbid it).
 *   2. Signing could never finish on a booking that already had an SAP Sales Order No.: the field is
 *      unique, the copy onto the new buyer's booking was refused as a duplicate, and the whole
 *      signing rolled back and reopened the task.
 */
@IsTest
private class DoaRejectionAndSigningTest {

    private static Case raise(String settlement) {
        Document_Master__c master = new Document_Master__c(Name = 'Deed of Assignment - Individual',
            Case_Type__c = 'Deed of Assignment', Buyer_Type__c = 'Individual');
        insert master;
        insert new List<Document_category__c>{
            new Document_category__c(Name = 'Confirmed DOA', Document_Master__c = master.Id,
                Mandatory__c = false, Sort_Order__c = 1),
            new Document_category__c(Name = 'Signed DOA', Document_Master__c = master.Id,
                Mandatory__c = false, Sort_Order__c = 2)
        };
        Case record = new Case(Subject = 'DOA ' + settlement, Type = 'Deed of Assignment', Status = 'New',
            Amount_Settlement_Type__c = settlement, New_Buyer_Name__c = 'Nimal Perera',
            New_Buyer_Email__c = 'nimal@example.com', New_Buyer_Phone__c = '0712345678');
        insert record;
        return record;
    }

    private static Task openTask(Id caseId, String subject) {
        return [SELECT Id FROM Task WHERE WhatId = :caseId AND Subject = :subject AND IsClosed = false
                ORDER BY CreatedDate DESC LIMIT 1];
    }

    private static void close(Task record) {
        record.Status = 'Completed';
        update record;
    }

    private static void fileIn(Id caseId, String folderName) {
        Document__c folder = new Document__c(Name = folderName, Case__c = caseId);
        insert folder;
        insert new Sub_Document__c(Name = folderName + ' scan', Document__c = folder.Id);
    }

    // A case in front of two test approvers, as the dual approval puts it
    private static Case submitted() {
        List<User> approvers = new List<User>();
        System.runAs(new User(Id = UserInfo.getUserId())) {
            Id finance = [SELECT Id FROM Profile WHERE Name = 'JKP - Finance' LIMIT 1].Id;
            for (Integer i = 0; i < 2; i++) {
                approvers.add(new User(FirstName = 'Approver', LastName = 'DOA ' + i, Alias = 'doarj' + i,
                    Email = 'doa.approver' + i + '@example.com',
                    Username = 'doa.reject' + i + '@example.com.' + System.now().getTime(),
                    ProfileId = finance, TimeZoneSidKey = 'Asia/Colombo', LocaleSidKey = 'en_US',
                    EmailEncodingKey = 'UTF-8', LanguageLocaleKey = 'en_US'));
            }
            insert approvers;
        }
        Case record = raise('Before DOA');
        update new Case(Id = record.Id, Finance_Approver__c = approvers[0].Id, CFO_Approver__c = approvers[1].Id);

        Approval.ProcessSubmitRequest request = new Approval.ProcessSubmitRequest();
        request.setObjectId(record.Id);
        request.setProcessDefinitionNameOrId('DOA_Financial_Dual_Approval');
        Approval.process(request);
        return record;
    }

    private static Approval.ProcessWorkitemRequest reject(Id caseId, String comment) {
        ProcessInstanceWorkitem item = [
            SELECT Id FROM ProcessInstanceWorkitem WHERE ProcessInstance.TargetObjectId = :caseId LIMIT 1
        ];
        Approval.ProcessWorkitemRequest decision = new Approval.ProcessWorkitemRequest();
        decision.setWorkitemId(item.Id);
        decision.setAction('Reject');
        decision.setComments(comment);
        return decision;
    }

    @IsTest
    static void aRejectionWithoutACommentIsRefused() {
        Case record = submitted();

        String refusal;
        Test.startTest();
        try {
            Approval.process(reject(record.Id, null));
        } catch (DmlException e) {
            refusal = e.getMessage();
        }
        Test.stopTest();

        Assert.isNotNull(refusal, 'A rejection with no comment must not go through.');
        Assert.isTrue(refusal.contains('Please enter a comment before rejecting'), refusal);
        Assert.areEqual('Pending', [SELECT DOA_Approval_Status__c FROM Case WHERE Id = :record.Id].DOA_Approval_Status__c,
            'The case stays with the approvers.');
        Assert.isTrue([SELECT COUNT() FROM ProcessInstanceWorkitem WHERE ProcessInstance.TargetObjectId = :record.Id] > 0,
            'The request is still open.');
    }

    @IsTest
    static void aRejectionWithACommentGoesThrough() {
        Case record = submitted();

        Test.startTest();
        Approval.ProcessResult result = Approval.process(reject(record.Id, 'NIC copy unreadable, please re-upload.'));
        Test.stopTest();

        Assert.isTrue(result.isSuccess(), 'Rejection refused: ' + result.getErrors());
        Case after = [SELECT DOA_Approval_Status__c, Rejection_Comments__c FROM Case WHERE Id = :record.Id];
        Assert.areEqual('Rejected', after.DOA_Approval_Status__c);
        Assert.areEqual('NIC copy unreadable, please re-upload.', after.Rejection_Comments__c,
            'The comment goes back to Customer Service on the case.');
    }

    @IsTest
    static void aStatusChangedByHandIsLeftAlone() {
        Case record = raise('Before DOA');
        update new Case(Id = record.Id, DOA_Approval_Status__c = 'Rejected');
        Assert.areEqual('Rejected', [SELECT DOA_Approval_Status__c FROM Case WHERE Id = :record.Id].DOA_Approval_Status__c,
            'No approval behind it, so there is no approver comment to ask for.');
    }

    @IsTest
    static void signingFinishesOnABookingThatHasASalesOrderNo() {
        Account seller = new Account(Name = 'Outgoing Buyer');
        insert seller;
        Opportunity booking = new Opportunity(Name = 'Unit A-1204', AccountId = seller.Id, StageName = 'SPA Signing',
            CloseDate = Date.today().addDays(30), SAP_Sales_Order_No__c = 'SO-DOA-TEST-1');
        insert booking;

        Case record = raise('Before DOA');
        update new Case(Id = record.Id, DOA_Approval_Status__c = 'Approved', Opportunity__c = booking.Id);
        fileIn(record.Id, 'Confirmed DOA');
        close(openTask(record.Id, Case_DeedOfAssignment.TASK_LEGAL_AMEND));

        Test.startTest();
        close(openTask(record.Id, Case_DeedOfAssignment.TASK_SIGNING));
        Test.stopTest();

        Opportunity cancelled = [SELECT StageName, SAP_Sales_Order_No__c, Replaced_By_Opportunity__c
                                 FROM Opportunity WHERE Id = :booking.Id];
        Assert.areEqual('Cancelled', cancelled.StageName, 'The unit moved, so the outgoing booking is cancelled.');
        Assert.areEqual('SO-DOA-TEST-1', cancelled.SAP_Sales_Order_No__c, 'The outgoing booking keeps its own order.');
        Assert.isNotNull(cancelled.Replaced_By_Opportunity__c, 'The new buyer\'s booking exists.');
        Assert.isNull([SELECT SAP_Sales_Order_No__c FROM Opportunity WHERE Id = :cancelled.Replaced_By_Opportunity__c]
            .SAP_Sales_Order_No__c, 'A unique value is never copied onto the new booking.');
        Assert.areEqual(1, [SELECT COUNT() FROM Task WHERE WhatId = :record.Id
            AND Subject = :Case_DeedOfAssignment.TASK_UPLOAD_SIGNED_DOA], 'The lane moves on to the signed deed.');
        Assert.areEqual(1, [SELECT COUNT() FROM Task WHERE WhatId = :record.Id
            AND Subject = :Case_DeedOfAssignment.TASK_SIGNING AND IsClosed = true], 'Signing stays closed.');
    }
}