/**
 * My Properties on the customer portal: the car parks shown are the booking's own (Opportunity.No_Of_Car_Parks__c)
 * and Square Feet is the unit's super built-up area (as in the mobile app's API_PropertyDetails). The details follow
 * that API too: the booking's payment schedule with each milestone's Pay Date as its tranche date, its price including
 * tax and currency, the escrow account number, and the customer's live booking of the unit rather than a cancelled one.
 */
@IsTest
private class CustomerPortalMyPropertiesTest {

    private static final String DOMAIN = '@my-properties-test.example.com';
    private static final String CUSTOMER_ALIAS = 'cpmprop';

    @TestSetup
    static void createCustomerWithABooking() {
        UserRole role = new UserRole(Name = 'My Properties Test Owner');
        User owner = newUser([SELECT Id FROM Profile WHERE Name = 'System Administrator' LIMIT 1].Id, 'cpmown', 'Owner');
        System.runAs(new User(Id = UserInfo.getUserId())) {
            insert role;
            owner.UserRoleId = role.Id;
            insert owner;
        }
        Id customerProfileId = [SELECT Id FROM Profile WHERE Name = 'Customer Community Plus User Cloned' LIMIT 1].Id;
        System.runAs(owner) {
            Account buyer = new Account(Name = 'My Properties Buyer',
                RecordTypeId = Schema.SObjectType.Account.getRecordTypeInfosByDeveloperName().get('Customer').getRecordTypeId());
            insert buyer;
            Contact contact = new Contact(FirstName = 'Mia', LastName = 'Buyer', Email = 'mia' + DOMAIN, AccountId = buyer.Id);
            insert contact;
            User customer = newUser(customerProfileId, CUSTOMER_ALIAS, 'Buyer');
            customer.ContactId = contact.Id;
            insert customer;

            Project__c project = new Project__c(Name = 'My Properties Project', Email__c = 'project' + DOMAIN,
                Location__Latitude__s = 6.9271, Location__Longitude__s = 79.8612);
            insert project;
            Block__c block = new Block__c(Name = 'Tower A', Project__c = project.Id);
            insert block;
            Floor__c floor = new Floor__c(Floor_No__c = 12, Block__c = block.Id, Project__c = project.Id);
            insert floor;
            Unit__c unit = new Unit__c(Unit_Name_Code__c = 'B212TZ1', Floor__c = floor.Id, Super_Built_Up_Area_sq_ft__c = 1020);
            insert unit;
            insert new Opportunity(Name = 'My Properties Booking', AccountId = buyer.Id, Unit__c = unit.Id,
                No_Of_Car_Parks__c = 2, StageName = 'Offer Letter and Deposit Collection',
                CloseDate = Date.today().addMonths(3));
        }
    }

    private static User newUser(Id profileId, String alias, String lastName) {
        return new User(ProfileId = profileId, LastName = lastName, Alias = alias, Email = alias + DOMAIN,
            Username = alias + '.' + UserInfo.getOrganizationId() + DOMAIN, TimeZoneSidKey = 'Asia/Colombo',
            LocaleSidKey = 'en_US', EmailEncodingKey = 'UTF-8', LanguageLocaleKey = 'en_US');
    }

    private static User customer() {
        return [SELECT Id FROM User WHERE Alias = :CUSTOMER_ALIAS AND Email = :CUSTOMER_ALIAS + DOMAIN LIMIT 1];
    }

    @IsTest
    static void myPropertiesShowTheCarParksOfTheBooking() {
        CustomerPortalController.MyPropertiesPageData data;
        System.runAs(customer()) {
            data = CustomerPortalController.getMyProperties();
        }

        Assert.areEqual(1, data.properties.size());
        Assert.areEqual('B212TZ1', data.properties[0].unitNumber);
        Assert.areEqual('2', data.properties[0].carParks, 'Car parks come from the booking, shown as a whole number.');
        Assert.areEqual('My Properties Project', data.properties[0].projectName);
    }

    @IsTest
    static void propertyDetailsShowTheSuperBuiltUpAreaAsSquareFeet() {
        Id unitId = [SELECT Id FROM Unit__c WHERE Unit_Name_Code__c = 'B212TZ1'].Id;
        CustomerPortalController.MyProperty property;
        System.runAs(customer()) {
            property = CustomerPortalController.getMyPropertyDetails(unitId);
        }

        CustomerPortalController.BookingDetail booking = property.bookingDetails[0];
        Assert.areEqual('1020', booking.squareFeet, 'Square Feet is the super built-up area, as in the mobile app.');
        Assert.areEqual('2', booking.carParks);
        Assert.areEqual('Tower A', booking.towerBlockVilla);
    }

    @IsTest
    static void aBookingWithoutCarParksShowsNone() {
        Opportunity booking = [SELECT Id FROM Opportunity WHERE Name = 'My Properties Booking'];
        booking.No_Of_Car_Parks__c = null;
        update booking;

        CustomerPortalController.MyPropertiesPageData data;
        System.runAs(customer()) {
            data = CustomerPortalController.getMyProperties();
        }

        Assert.areEqual('', data.properties[0].carParks);
    }

    @IsTest
    static void propertyDetailsFollowTheMobileApp() {
        Opportunity booking = [SELECT Id, AccountId, Unit__c, CurrencyIsoCode FROM Opportunity WHERE Name = 'My Properties Booking'];
        booking.Total_Amount_Including_Tax__c = 21169460;
        update booking;
        insert new List<Payment_Schedule__c>{
            new Payment_Schedule__c(Opportunity__c = booking.Id, Name = 'Upon completion', Installment__c = 90,
                Installment_Sequence__c = 2, Due_Date__c = Date.newInstance(2026, 9, 21), Agreement_Value__c = 1000,
                Tax_Amount__c = 0),
            new Payment_Schedule__c(Opportunity__c = booking.Id, Name = 'Booking Amount', Installment__c = 10,
                Installment_Sequence__c = 1, Due_Date__c = Date.newInstance(2026, 8, 20),
                Pay_Date__c = Date.newInstance(2026, 8, 25), Agreement_Value__c = 500000, Tax_Amount__c = 40667)
        };
        insert new Escrow_Account__c(Unit__c = booking.Unit__c, Status__c = true, Account_Number__c = 188908987828L);
        // An older, cancelled booking of the same unit is not the one shown
        Opportunity cancelled = new Opportunity(Name = 'My Properties Cancelled', AccountId = booking.AccountId,
            Unit__c = booking.Unit__c, StageName = 'Cancelled', CloseDate = Date.today(), Total_Amount_Including_Tax__c = 5);
        System.runAs([SELECT Id FROM User WHERE Alias = 'cpmown' LIMIT 1][0]) {
            insert cancelled;
        }
        Test.setCreatedDate(cancelled.Id, Datetime.now().addDays(1));

        CustomerPortalController.MyProperty property;
        System.runAs(customer()) {
            property = CustomerPortalController.getMyPropertyDetails(booking.Unit__c);
        }

        String currencyCode = booking.CurrencyIsoCode;
        Assert.areEqual(currencyCode, property.currencyCode);
        CustomerPortalController.BookingDetail details = property.bookingDetails[0];
        Assert.areEqual(currencyCode + ' 21,169,460.00', details.purchasedPrice, 'The price including tax, of the live booking.');
        Assert.areEqual('188908987828', details.escrowAccountNumber);

        Assert.areEqual(2, property.paymentPlan.size());
        Assert.areEqual('Booking Amount', property.paymentPlan[0].description, 'Milestones in their sequence, by name.');
        Assert.areEqual('10', property.paymentPlan[0].percentage);
        Assert.areEqual('25/08/2026', property.paymentPlan[0].trancheDate, 'The tranche date is the Pay Date, not the Due Date.');
        Assert.areEqual(currencyCode + ' 540,667.00', property.paymentPlan[0].amount);
        Assert.areEqual('', property.paymentPlan[1].trancheDate, 'No Pay Date yet: the tranche date stays blank.');
        Assert.areEqual(currencyCode + ' 541,667.00', property.paymentPlanTotal);
    }

    // QA 2026-12-16, pointers 3, 5, 6: the primary applicant comes first, whatever order the applicants were added
    // in, and every applicant card carries the NIC and the date of birth of the applicant's account. A booking gets
    // its buyer as the primary applicant when it is created (OpportunityTriggerHandler).
    @IsTest
    static void thePrimaryApplicantComesFirstWithNicAndDateOfBirth() {
        Opportunity booking = [SELECT Id, AccountId, Unit__c FROM Opportunity WHERE Name = 'My Properties Booking'];
        update new Account(Id = booking.AccountId, NIC_Number__c = '199845612345', Date_Of_Birth__c = Date.newInstance(1994, 10, 23));
        Account coBuyer = new Account(Name = 'Co Buyer',
            RecordTypeId = Schema.SObjectType.Account.getRecordTypeInfosByDeveloperName().get('Customer').getRecordTypeId());
        insert coBuyer;
        Applicant__c co = new Applicant__c(Opportunity__c = booking.Id, Account__c = coBuyer.Id, IsPrimary__c = false);
        insert co;
        // The co-applicant's record is the older one: the cards do not follow the order the records were made in
        Test.setCreatedDate(co.Id, Datetime.now().addDays(-2));
        // (an org whose booking trigger does not add the buyer as the primary applicant gets one here)
        List<Applicant__c> primaries = [SELECT Id FROM Applicant__c WHERE Opportunity__c = :booking.Id AND IsPrimary__c = true LIMIT 1];
        if (primaries.isEmpty()) {
            primaries.add(new Applicant__c(Opportunity__c = booking.Id, Account__c = booking.AccountId, IsPrimary__c = true));
            insert primaries;
        }
        Test.setCreatedDate(primaries[0].Id, Datetime.now().addDays(-1));

        CustomerPortalController.MyProperty property;
        System.runAs(customer()) {
            property = CustomerPortalController.getMyPropertyDetails(booking.Unit__c);
        }

        Assert.areEqual(2, property.applicants.size());
        Assert.areEqual('My Properties Buyer', property.applicants[0].name, 'The primary applicant is the first card.');
        Assert.areEqual('First Applicant', property.applicants[0].applicantType);
        Assert.areEqual('199845612345', property.applicants[0].nic);
        Assert.areEqual('23/10/1994', property.applicants[0].dateOfBirth);
        Assert.areEqual('Co Buyer', property.applicants[1].name);
    }

    // With no applicant marked primary, the booking's own account is the first applicant
    @IsTest
    static void withoutAPrimaryApplicantTheBuyerComesFirst() {
        Opportunity booking = [SELECT Id, Unit__c FROM Opportunity WHERE Name = 'My Properties Booking'];
        List<Applicant__c> made = [SELECT Id FROM Applicant__c WHERE Opportunity__c = :booking.Id];
        for (Applicant__c applicant : made) {
            applicant.IsPrimary__c = false;
        }
        update made;
        Account other = new Account(Name = 'Co Buyer',
            RecordTypeId = Schema.SObjectType.Account.getRecordTypeInfosByDeveloperName().get('Customer').getRecordTypeId());
        insert other;
        Applicant__c co = new Applicant__c(Opportunity__c = booking.Id, Account__c = other.Id, IsPrimary__c = false);
        insert co;
        Test.setCreatedDate(co.Id, Datetime.now().addDays(-2));

        CustomerPortalController.MyProperty property;
        System.runAs(customer()) {
            property = CustomerPortalController.getMyPropertyDetails(booking.Unit__c);
        }

        Assert.areEqual(2, property.applicants.size(), 'The buyer is shown once.');
        Assert.areEqual('My Properties Buyer', property.applicants[0].name);
        Assert.areEqual('Co Buyer', property.applicants[1].name);
    }

    // QA 2026-12-16, pointers 4 and 6: the booking's SAP sales order number; a booking paid into the bank account
    // shows the bank details, one paid into an escrow account shows the escrow number and no bank details
    @IsTest
    static void escrowOrBankAndTheSalesOrderNumber() {
        Opportunity booking = [SELECT Id, Unit__c FROM Opportunity WHERE Name = 'My Properties Booking'];
        Id projectId = [SELECT Id FROM Project__c WHERE Name = 'My Properties Project'].Id;
        Bank_Detail__c bank = new Bank_Detail__c(Project__c = projectId, Active__c = true, Account_Holder_Name__c = 'JKP Collections',
            Account_Number__c = '1002003004', Bank_Name__c = 'DFCC Bank', Branch_Name__c = 'Colombo', Swift_Code__c = 'DFCCLKLX');
        insert bank;
        update new Opportunity(Id = booking.Id, Bank_Detail__c = bank.Id, SAP_Sales_Order_No__c = '0090012345');

        CustomerPortalController.BookingDetail viaBank;
        System.runAs(customer()) {
            viaBank = CustomerPortalController.getMyPropertyDetails(booking.Unit__c).bookingDetails[0];
        }
        Assert.areEqual('0090012345', viaBank.salesOrderNo);
        Assert.isFalse(viaBank.hasEscrow);
        Assert.areEqual('DFCC Bank', viaBank.bankDetails.bankName);
        Assert.areEqual('1002003004', viaBank.bankDetails.accountNo);
        Assert.areEqual('JKP Collections', viaBank.bankDetails.accountName);

        insert new Escrow_Account__c(Opportunity__c = booking.Id, Unit__c = booking.Unit__c, Status__c = true,
            Account_Number__c = 188908987828L);
        CustomerPortalController.BookingDetail viaEscrow;
        System.runAs(customer()) {
            viaEscrow = CustomerPortalController.getMyPropertyDetails(booking.Unit__c).bookingDetails[0];
        }
        Assert.isTrue(viaEscrow.hasEscrow);
        Assert.areEqual('188908987828', viaEscrow.escrowAccountNumber);
        Assert.isNull(viaEscrow.bankDetails.bankName, 'An escrow booking shows no bank details.');
    }

    // A booking made before its collection account was mapped shows the project's active bank account
    @IsTest
    static void aBookingWithoutAMappedAccountShowsTheProjectsBank() {
        Opportunity booking = [SELECT Id, Unit__c, CurrencyIsoCode FROM Opportunity WHERE Name = 'My Properties Booking'];
        Id projectId = [SELECT Id FROM Project__c WHERE Name = 'My Properties Project'].Id;
        update new Opportunity(Id = booking.Id, Project__c = projectId);
        insert new Bank_Detail__c(Project__c = projectId, Active__c = true, CurrencyIsoCode = booking.CurrencyIsoCode,
            Account_Holder_Name__c = 'JKP Collections', Account_Number__c = '1002003004', Bank_Name__c = 'DFCC Bank');

        CustomerPortalController.BookingDetail details;
        System.runAs(customer()) {
            details = CustomerPortalController.getMyPropertyDetails(booking.Unit__c).bookingDetails[0];
        }
        Assert.areEqual('DFCC Bank', details.bankDetails.bankName);
        Assert.areEqual('1002003004', details.bankDetails.accountNo);
    }

    // QA 2026-12-16, pointer 17: the Support page lists every unit of the customer, as the mobile app does, with
    // "DLP not started" for a unit whose defects liability period has not begun
    @IsTest
    static void supportListsEveryUnitWithItsDlp() {
        // a newer booking of someone else on the same unit (as on the shared test units) does not hide the customer's unit
        Opportunity mine = [SELECT Id, Unit__c FROM Opportunity WHERE Name = 'My Properties Booking'];
        Account other = new Account(Name = 'Another Buyer');
        insert other;
        Opportunity theirs = new Opportunity(Name = 'Another Booking', AccountId = other.Id, Unit__c = mine.Unit__c,
            StageName = 'Offer Letter and Deposit Collection', CloseDate = Date.today().addMonths(3));
        insert theirs;
        Test.setCreatedDate(theirs.Id, Datetime.now().addDays(1));

        CustomerPortalController.SupportPageData page;
        System.runAs(customer()) {
            page = CustomerPortalController.getSupportPageData();
        }
        Assert.areEqual(1, page.unitDlps.size());
        Assert.areEqual('B212TZ1', page.unitDlps[0].unitName);
        Assert.isFalse(page.unitDlps[0].running);
        Assert.areEqual('Defects Liability Period(DLP) - B212TZ1: DLP not started', page.unitDlps[0].label);
        Assert.areEqual(0, page.dlpPeriods.size(), 'Only a running DLP shows as a chip without a unit picked.');
        Boolean projectOffered = false;
        for (CustomerPortalController.PropertyOption option : page.projectFilters) {
            projectOffered = projectOffered || option.value == 'My Properties Project';
        }
        Assert.isTrue(projectOffered, 'The project filter offers the projects of the customer\'s units, not only of their tickets.');
    }

    // QA 2026-12-16, dashboard: the Support ring shows one unit at a time (as Handover), with that unit's open tickets
    @IsTest
    static void dashboardSupportCountsTheOpenTicketsOfEachUnit() {
        Opportunity mine = [SELECT Id, AccountId, Unit__c FROM Opportunity WHERE Name = 'My Properties Booking'];
        String closedStatus = [SELECT ApiName FROM CaseStatus WHERE IsClosed = true LIMIT 1].ApiName;
        insert new List<Case>{
            new Case(AccountId = mine.AccountId, Unit__c = mine.Unit__c, Origin = 'Web', Subject = 'Lift noise',
                Description = 'The lift makes a noise.'),
            new Case(AccountId = mine.AccountId, Unit__c = mine.Unit__c, Origin = 'Web', Subject = 'Door',
                Description = 'The door was fixed.', Status = closedStatus),
            new Case(AccountId = mine.AccountId, Origin = 'Web', Subject = 'General',
                Description = 'A question without a unit.')
        };

        CustomerPortalController.DashboardData dashboard;
        System.runAs(customer()) {
            dashboard = CustomerPortalController.getDashboardData();
        }
        Assert.areEqual(2, dashboard.supportData.pendingCount, 'The total still counts every open ticket.');
        Assert.areEqual(1, dashboard.supportData.units.size(), 'One entry per unit, as the Handover ring.');
        CustomerPortalController.DashSupportUnit unit = dashboard.supportData.units[0];
        Assert.areEqual('B212TZ1', unit.unitNumber);
        Assert.areEqual('My Properties Project', unit.projectName);
        Assert.areEqual(1, unit.pendingCount, 'Only the open ticket of this unit.');
        Assert.areEqual(50, unit.progress, 'One of the unit\'s two tickets is open.');
        Assert.areEqual(1, dashboard.handoverData.units.size());
    }

    // QA 2026-12-16, pointers 15, 16, 23: a visit card shows the SAP sales order number and customer code (not
    // record ids) and, with no CS member on the booking, the booking owner as the CRM / handover person
    @IsTest
    static void visitCardsShowSapNumbersAndTheHandoverPerson() {
        Opportunity booking = [SELECT Id, AccountId, Unit__c FROM Opportunity WHERE Name = 'My Properties Booking'];
        update new Opportunity(Id = booking.Id, SAP_Sales_Order_No__c = '0090012345');
        Id projectId = [SELECT Id FROM Project__c WHERE Name = 'My Properties Project'].Id;
        insert new Visit__c(Opportunity__c = booking.Id, Account__c = booking.AccountId, Project__c = projectId,
            Unit__c = booking.Unit__c, Visit_Date__c = Date.today().addDays(5), Visit_Time__c = Time.newInstance(10, 30, 0, 0));

        CustomerPortalController.MyVisitsPageData data;
        System.runAs(customer()) {
            data = CustomerPortalController.getMyVisitsPageData();
        }
        Assert.areEqual(1, data.upcomingVisits.size());
        CustomerPortalController.Visit card = data.upcomingVisits[0];
        Assert.areEqual('0090012345', card.salesOrderNo, 'The SAP sales order number, not the booking id.');
        Assert.areEqual(String.valueOf(booking.Id), card.bookingId, 'The booking id stays for the follow-up visit.');
        Assert.isTrue(String.isBlank(card.customerId), 'No SAP customer code yet: blank, never the account id.');
        Assert.areEqual('Owner', card.crmHandoverPerson, 'No CS member: the booking owner.');
    }

    // QA 2026-12-16, pointer 18: the reschedule pop-up gives the new date and time as Figma writes them
    @IsTest
    static void rescheduleConfirmsTheTimeAsFigmaWritesIt() {
        Opportunity booking = [SELECT Id, AccountId, Unit__c FROM Opportunity WHERE Name = 'My Properties Booking'];
        Id projectId = [SELECT Id FROM Project__c WHERE Name = 'My Properties Project'].Id;
        Visit__c visit = new Visit__c(Opportunity__c = booking.Id, Account__c = booking.AccountId, Project__c = projectId,
            Unit__c = booking.Unit__c, Visit_Date__c = Date.today().addDays(5), Visit_Time__c = Time.newInstance(10, 30, 0, 0));
        insert visit;
        Date day = Date.today().addDays(9);
        CustomerPortalController.VisitActionResponse response;
        System.runAs(customer()) {
            response = CustomerPortalController.rescheduleVisit(visit.Id, 'My Properties Project', String.valueOf(day),
                '14:30', 'Travel', null);
        }
        String expected = Datetime.newInstance(day, Time.newInstance(0, 0, 0, 0)).format('dd/MM/yyyy') + ' at 02:30 PM';
        Assert.isTrue(response.message.contains(expected), response.message);
        Assert.isFalse(response.message.contains('14:30'), 'Not the 24-hour time the picker sends.');
    }

    // QA 2026-12-16, pointer 25: the referral mobile number has the digits of the country picked (9 for Sri Lanka)
    @IsTest
    static void referralMobileHasTheDigitsOfItsCountry() {
        update new Project__c(Id = [SELECT Id FROM Project__c WHERE Name = 'My Properties Project'].Id, Active__c = true);
        CustomerPortalController.ReferralPageData page;
        String refusal;
        System.runAs(customer()) {
            page = CustomerPortalController.getReferralPageData();
            try {
                CustomerPortalController.sendReferral('My Properties Project', 'Ravi Friend', '9477123456', '+94');
            } catch (AuraHandledException e) {
                refusal = e.getMessage();
            }
        }
        Boolean hasSriLanka = false;
        for (CustomerPortalController.CountryCodeOption option : page.countryCodes) {
            hasSriLanka = hasSriLanka || (option.dialCode == '+94' && option.maxLength == 9);
        }
        Assert.isTrue(hasSriLanka, 'The picker offers Sri Lanka with its 9 digits.');
        Assert.isNotNull(refusal, 'Ten digits after +94 is refused.');
        Assert.isTrue(refusal.contains('9-digit'), refusal);
        Assert.areEqual('Referral Sent', page.successMessage.heading);
        Assert.isFalse(page.successMessage.message.contains(' .'), 'No stray full stop in the pop-up text.');
    }

    @IsTest
    static void projectSlabIsTheGroundFloorPlusItsFloors() {
        Id projectId = [SELECT Id FROM Project__c WHERE Name = 'My Properties Project'].Id;
        update new Project__c(Id = projectId, Active__c = true);   // the project page shows active projects only
        partnerWebPortalMarketingController.ProjectDetail detail;
        System.runAs(customer()) {
            detail = CustomerPortalController.getProjectDetails(projectId);
        }
        Assert.areEqual('G+1', detail.slab, 'One floor in the project: G+1, as the mobile app shows it.');
    }

    @IsTest
    static void handoverListsTheirUnitAndItsChecklist() {
        Unit__c unit = [SELECT Id FROM Unit__c WHERE Unit_Name_Code__c = 'B212TZ1'];
        CustomerPortalController.HandoverPageData empty;
        System.runAs(customer()) {
            empty = CustomerPortalController.getHandoverData(null);
        }
        Assert.areEqual(1, empty.properties.size(), 'Every unit of theirs is in the picker.');
        Assert.areEqual('My Properties Project - B212TZ1', empty.properties[0].name);
        Assert.areEqual(String.valueOf(unit.Id), empty.selectedProperty.id);
        Assert.areEqual(0, empty.checklistCards.size(), 'No QC Request yet: no checklist.');

        QC_Request__c request = new QC_Request__c(Unit__c = unit.Id);
        insert request;
        QC_Checklist_Questionnaire__c floor = new QC_Checklist_Questionnaire__c(Question__c = 'Floor tiles laid',
            Section__c = 'Kitchen', Question_Category__c = 'Flooring', Question_Type__c = 'Civil Items',
            Display_Order__c = 1, Is_Active__c = true);
        QC_Checklist_Questionnaire__c sink = new QC_Checklist_Questionnaire__c(Question__c = 'Sink fitted',
            Section__c = 'Kitchen', Question_Category__c = 'Plumbing', Question_Type__c = 'MEP Items',
            Display_Order__c = 0, Is_Active__c = true);
        insert new List<QC_Checklist_Questionnaire__c>{ floor, sink };
        insert new List<QC_Checklist_Responses__c>{
            new QC_Checklist_Responses__c(QC_Request__c = request.Id, QC_Checklist_Questionnaire__c = floor.Id,
                External_Completed__c = true),
            new QC_Checklist_Responses__c(QC_Request__c = request.Id, QC_Checklist_Questionnaire__c = sink.Id,
                External_Completed__c = false, External_Remarks__c = 'Leaks under the basin')
        };

        CustomerPortalController.HandoverPageData data;
        CustomerPortalController.DashboardData dashboard;
        System.runAs(customer()) {
            data = CustomerPortalController.getHandoverData(unit.Id);
            dashboard = CustomerPortalController.getDashboardData();
        }
        Assert.areEqual(1, data.checklistCards.size(), 'One card per room.');
        CustomerPortalController.HandoverChecklistCard kitchen = data.checklistCards[0];
        Assert.areEqual('Kitchen', kitchen.title);
        Assert.areEqual(2, kitchen.checklistItems.size());
        Assert.areEqual('Flooring', kitchen.checklistItems[0].activity, 'Civil items come before MEP items.');
        Assert.areEqual('Completed', kitchen.checklistItems[0].status);
        Assert.areEqual('Pending', kitchen.checklistItems[1].status);
        Assert.areEqual('Leaks under the basin', kitchen.checklistItems[1].remarks);
        Assert.areEqual('1 action item required', kitchen.description);
        Assert.areEqual('In Rectification', kitchen.status);

        Assert.areEqual(1, dashboard.handoverData.units.size(), 'The dashboard ring has one entry per unit.');
        Assert.areEqual(50, dashboard.handoverData.units[0].percentage);
        Assert.areEqual('B212TZ1', dashboard.handoverData.units[0].unitNumber);
    }
}