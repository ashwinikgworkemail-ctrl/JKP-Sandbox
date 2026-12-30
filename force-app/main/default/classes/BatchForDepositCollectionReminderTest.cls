@isTest
private class BatchForDepositCollectionReminderTest {

    @TestSetup
    static void setupTestData() {
        Project__c proj = new Project__c();
        proj.Name = 'Test Reminder Project';
        proj.Deposit_Collection_Threshold__c = 3;
        proj.Email__c = 'projects@example.com';
        proj.Location__Latitude__s = 6.9271;
        proj.Location__Longitude__s = 79.8612;
        insert proj;

        List<Task_Master__c> existingTM = [
            SELECT Id FROM Task_Master__c
            WHERE Task_Subject__c = 'Deposit Amount Overdue' AND Object_Type__c = 'Opportunity'
        ];
        if (existingTM.isEmpty()) {
            insert new Task_Master__c(
                Task_Subject__c = 'Deposit Amount Overdue', Object_Type__c = 'Opportunity',
                Action_Type__c = 'Component', Action_URL__c = 'depositOverdue', IsActive__c = true
            );
        }

        // The due date is stamped when the offer letter issues (issue date + project window).
        // 1. Past due, no schedule, nothing paid -> overdue
        Opportunity opp1 = booking('Opp 1 Overdue No PS', proj.Id, Date.today().addDays(-2));
        opp1.Token_Amount__c = 1000;
        // 2. Past due, deposit 5000, 2000 paid -> overdue
        Opportunity opp2 = booking('Opp 2 Overdue Partial Paid', proj.Id, Date.today().addDays(-1));
        // 3. Past due, deposit 5000 paid in full -> nothing
        Opportunity opp3 = booking('Opp 3 Fully Paid', proj.Id, Date.today().addDays(-2));
        // 4. Not due yet -> nothing
        Opportunity opp4 = booking('Opp 4 Within Threshold', proj.Id, Date.today().addDays(2));
        insert new List<Opportunity>{ opp1, opp2, opp3, opp4 };

        // The first schedule row is the booking amount (the deposit).
        insert new List<Payment_Schedule__c>{ depositRow(opp2.Id), depositRow(opp3.Id) };

        insert new List<Receipt_Log__c>{
            new Receipt_Log__c(Opportunity__c = opp2.Id, Amount__c = 2000, Type__c = 'Credit',
                Variance_Note__c = 'First part of the deposit'),
            new Receipt_Log__c(Opportunity__c = opp3.Id, Amount__c = 5000, Type__c = 'Credit')
        };
    }

    private static Opportunity booking(String name, Id projectId, Date due) {
        return new Opportunity(
            Name = name, StageName = 'Offer Letter and Deposit Collection', CloseDate = Date.today().addDays(30),
            Project__c = projectId, Offer_Letter_Issued_Date__c = due.addDays(-3), Deposit_Window_Days__c = 3,
            Deposit_Due_Date__c = due
        );
    }

    private static Payment_Schedule__c depositRow(Id oppId) {
        return new Payment_Schedule__c(Name = 'Booking Amount', Opportunity__c = oppId, Installment_Sequence__c = 1,
            Agreement_Value__c = 5000, Tax_Amount__c = 0, Other_Charges__c = 0, Other_Tax_Amount__c = 0);
    }

    private static Map<String, Id> opps() {
        Map<String, Id> oppMap = new Map<String, Id>();
        for (Opportunity o : [SELECT Id, Name FROM Opportunity]) {
            oppMap.put(o.Name, o.Id);
        }
        return oppMap;
    }

    @isTest
    static void testBatchExecution() {
        Test.startTest();
        Database.executeBatch(new BatchForDepositCollectionReminder());
        Test.stopTest();

        Map<String, Id> oppMap = opps();
        List<Task> tasksForOpp1 = [SELECT Id, Subject, Status, Task_Master__c, Description FROM Task WHERE Subject = 'Deposit Amount Overdue' AND WhatId = :oppMap.get('Opp 1 Overdue No PS')];
        System.assertEquals(1, tasksForOpp1.size(), 'Opp 1 should have 1 Deposit Amount Overdue task created');
        System.assertEquals('Not Started', tasksForOpp1[0].Status, 'The task must use a valid Task status');
        System.assertNotEquals(null, tasksForOpp1[0].Task_Master__c);

        List<Task> tasksForOpp2 = [SELECT Id, Description FROM Task WHERE Subject = 'Deposit Amount Overdue' AND WhatId = :oppMap.get('Opp 2 Overdue Partial Paid')];
        System.assertEquals(1, tasksForOpp2.size(), 'Opp 2 should have 1 Deposit Amount Overdue task created');
        System.assert(tasksForOpp2[0].Description.contains(OpportunitySalesFlow.money(3000)), tasksForOpp2[0].Description);

        System.assertEquals(0, [SELECT COUNT() FROM Task WHERE Subject = 'Deposit Amount Overdue' AND WhatId = :oppMap.get('Opp 3 Fully Paid')],
            'Opp 3 should not have any tasks because deposit was fully paid');
        System.assertEquals(0, [SELECT COUNT() FROM Task WHERE Subject = 'Deposit Amount Overdue' AND WhatId = :oppMap.get('Opp 4 Within Threshold')],
            'Opp 4 should not have any tasks because it is not due yet');
    }

    @isTest
    static void testNoDuplicateTaskOnReExecution() {
        Test.startTest();
        Database.executeBatch(new BatchForDepositCollectionReminder());
        Test.stopTest();

        Database.executeBatch(new BatchForDepositCollectionReminder());

        List<Task> allOverdueTasks = [SELECT Id, WhatId FROM Task WHERE Subject = 'Deposit Amount Overdue'];
        System.assertEquals(2, allOverdueTasks.size(), 'Duplicate tasks should not be created on re-running the batch');
    }

    @isTest
    static void testScheduler() {
        Test.startTest();
        String cronExp = '0 0 0 15 3 ? 2030';
        String jobId = System.schedule('Test BatchForDepositCollectionReminder Scheduler', cronExp, new BatchForDepositCollectionReminder());
        Test.stopTest();

        System.assertNotEquals(null, jobId, 'Job should be scheduled successfully');
    }
}