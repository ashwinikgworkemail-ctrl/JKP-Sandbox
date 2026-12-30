public with sharing class UnitSelectorController {

    /*
     * Internal QC belongs to the unit, sold or not. Marking a unit raises its QC Request; if the
     * unit already has a booking (anything but Cancelled), that booking is tagged on the request.
     * Nothing else about the booking changes - no stage move. External QC starts later from Start
     * External QC on the booking once it is at Tranche Payment (ExternalQcStartController), on
     * this same request.
     */
    private static final String STAGE_CANCELLED = 'Cancelled';

    @AuraEnabled(cacheable=true)
    public static List<Company__c> getCompanies() {
        return [SELECT Id, Name FROM Company__c ORDER BY Name];
    }
    @AuraEnabled(cacheable=true)
    public static List<Project__c> getProjects(Id companyId) {
        if (companyId == null) {
            return new List<Project__c>();
        }
        return [ SELECT Id, Name FROM Project__c WHERE Company__c = :companyId ORDER BY Name ];
    }
    @AuraEnabled(cacheable=true)
    public static List<Block__c> getTowers(Id projectId) {
        if (projectId == null) {
            return new List<Block__c>();
        }
        return [SELECT Id, Name FROM Block__c WHERE Project__c = :projectId ORDER BY Name ];
    }
    @AuraEnabled(cacheable=true)
    public static List<Floor__c> getFloors(Id towerId) {
        if (towerId == null) {
            return new List<Floor__c>();
        }
        return [SELECT Id, Name FROM Floor__c WHERE Block__c = :towerId ORDER BY Name ];
    }
    @AuraEnabled(cacheable=true)
    public static List<Unit__c> getUnits(Id companyId,Id projectId,Id towerId,Id floorId) {
        if (floorId != null) {
            return [SELECT Id, Name, Unit_Name_Code__c FROM Unit__c WHERE Floor__c = :floorId  AND Internal_QC__c = false ORDER BY Name];
        }
        if (towerId != null) {
            return [SELECT Id, Name, Unit_Name_Code__c FROM Unit__c WHERE Floor__r.Block__c = :towerId   AND Internal_QC__c = false ORDER BY Name];
        }
        if (projectId != null) {
            return [ SELECT Id, Name, Unit_Name_Code__c FROM Unit__c WHERE Floor__r.Block__r.Project__c = :projectId  AND Internal_QC__c = false  ORDER BY Name];
        }
        if (companyId != null) {
            return [SELECT Id, Name, Unit_Name_Code__c FROM Unit__c WHERE Floor__r.Block__r.Project__r.Company__c = :companyId  AND Internal_QC__c = false ORDER BY Name ];
        }
        return new List<Unit__c>();
    }
    @AuraEnabled
    public static void updateInternalQC(List<Id> unitIds) {
        if (unitIds == null || unitIds.isEmpty()) {
            return;
        }
        List<Unit__c> unitsToUpdate = [SELECT Id,Internal_QC__c,Name,Floor__r.Name,Floor__r.Block__r.Name, Floor__r.Block__r.Project__r.Name,  Unit_Name_Code__c FROM Unit__c WHERE Id IN :unitIds];
        List<Unit__c> unitUpdates = new List<Unit__c>();
        for (Unit__c unit : unitsToUpdate) {
           // unit.Internal_QC__c = true;
            unitUpdates.add(new Unit__c(
            Id = unit.Id,
            Internal_QC__c = true
            ));
        }
        if (!unitUpdates.isEmpty()) {
            // Marking Internal QC is a controlled step of the QC flow. The engineer is not the
            // owner of the unit and does not need blanket edit rights on every unit to run it.
            new Elevated().save(unitUpdates);
        }
        List<User> qcOwners = [SELECT Id ,Name,Email,UserRole.Name  from User WHERE UserRole.Name ='Senior Manager QA' AND IsActive = true LIMIT 1];
        if (qcOwners.isEmpty()) {
            throw new AuraHandledException(
                'Active user "Senior Manager QA" was not found.'
            );
        }
        User qcOwner = qcOwners[0];
        // The unit's booking, if it has one: newest first, so a unit carrying several (test data,
        // or a resale still being settled) is tagged with the most recently worked one.
        Map<Id, Id> bookingByUnit = new Map<Id, Id>();
        for (Opportunity booking : new Elevated().bookingsOnUnits(unitIds)) {
            if (!bookingByUnit.containsKey(booking.Unit__c)) {
                bookingByUnit.put(booking.Unit__c, booking.Id);
            }
        }
        List<QC_Request__c> requestsToInsert = new List<QC_Request__c>();
        for (Unit__c unit : unitsToUpdate) {
            // Every marked unit gets its QC Request, tagged with the unit's booking when it has one.
            QC_Request__c qc = new QC_Request__c();
            qc.Unit__c = unit.Id;
            qc.Opportunity__c = bookingByUnit.get(unit.Id);
            qc.OwnerId = qcOwner.Id;
            requestsToInsert.add(qc);
        }
        if (requestsToInsert.isEmpty()) {
            return;
        }
        new Elevated().create(requestsToInsert);

        // ===============================
        // Get Logo Content Assets
        // ===============================
        Map<String, ContentAsset> logoAssetsMap = new Map<String, ContentAsset>();
        for (ContentAsset asset : [SELECT Id,DeveloperName, MasterLabel, ContentDocumentId,IsVisibleByExternalUsers FROM ContentAsset WHERE DeveloperName IN ('Logo_White', 'Logo_Blue') WITH SYSTEM_MODE
        ]) {
            logoAssetsMap.put(asset.DeveloperName, asset);
        }

        String orgId = UserInfo.getOrganizationId();
        String orgDomainUrl = URL.getOrgDomainUrl().toExternalForm();
        String jkpWhiteLogoUrl = '';
        String jkpBlueLogoUrl = '';
        if (logoAssetsMap.containsKey('Logo_White')) {
            ContentAsset whiteLogo = logoAssetsMap.get('Logo_White');
            jkpWhiteLogoUrl = orgDomainUrl + '/file-asset-public/' + whiteLogo.DeveloperName + '?oid=' + orgId;
        }

        if (logoAssetsMap.containsKey('Logo_Blue')) {
            ContentAsset blueLogo = logoAssetsMap.get('Logo_Blue');
            jkpBlueLogoUrl = orgDomainUrl + '/file-asset-public/' + blueLogo.DeveloperName + '?oid=' + orgId;
        }

        String baseUrl = URL.getOrgDomainUrl().toExternalForm();
        String unitRows = '';
        Map<Id, Unit__c> unitMap =new Map<Id, Unit__c>(unitsToUpdate);
        for (QC_Request__c qc : requestsToInsert) {
            Unit__c unit = unitMap.get(qc.Unit__c);
            if (unit == null) {
                continue;
            }
            String floorName = unit.Floor__r != null ? unit.Floor__r.Name : '';
            String blockName =unit.Floor__r != null && unit.Floor__r.Block__r != null  ? unit.Floor__r.Block__r.Name : '';
            String projectName = unit.Floor__r != null && unit.Floor__r.Block__r != null && unit.Floor__r.Block__r.Project__r != null ? unit.Floor__r.Block__r.Project__r.Name : '';
            // Unit r URL
            String unitUrl =baseUrl +'/lightning/r/Unit__c/' + unit.Id + '/view';
            // QC Request  URL
            String qcUrl = baseUrl +'/lightning/r/QC_Request__c/' + qc.Id +'/view';
            unitRows +='<tr>' +
                // UNIT NAME
                '<td style="' + 'padding:14px 10px;' +'border-bottom:1px solid #e5e9ee;' + '">' +
                    '<a href="' + unitUrl + '"' +' style="' + 'color:#1677c8;' + 'text-decoration:none;' +'font-weight:bold;' + 'font-size:13px;' +'">' +
                        unit.Name +
                    '</a>' +
                '</td>' +
                // UNIT CODE
                '<td style="' +'padding:14px 10px;' +'border-bottom:1px solid #e5e9ee;' +'font-size:12px;' +'color:#52606d;' +'">' +
                    (unit.Unit_Name_Code__c == null ? '' : unit.Unit_Name_Code__c) +
                '</td>' +
                // FLOOR
                '<td style="' +'padding:14px 10px;' +'border-bottom:1px solid #e5e9ee;' + 'font-size:12px;' + 'color:#52606d;' +'">' +
                    floorName +
                '</td>' +
                // BLOCK
                '<td style="' +'padding:14px 10px;' + 'border-bottom:1px solid #e5e9ee;' +'font-size:12px;' + 'color:#52606d;' + '">' +
                    blockName +
                '</td>' +
                // PROJECT
                '<td style="' + 'padding:14px 10px;' +'border-bottom:1px solid #e5e9ee;' +'font-size:12px;' + 'color:#52606d;' + '">' +
                    projectName +
                '</td>' +
                // VIEW REQUEST
                '<td style="' + 'padding:14px 10px;' + 'border-bottom:1px solid #e5e9ee;' +'">' +
                    '<a href="' + qcUrl + '"' + ' style="' + 'display:inline-block;' + 'background-color:#101f3d;' +'color:#ffffff;' + 'text-decoration:none;' + 'font-size:11px;' +  'font-weight:bold;' + 'padding:8px 11px;' + 'white-space:nowrap;' + '">' +
                        'View Request' +
                    '</a>' +
                '</td>' +
            '</tr>';
        } 
        List<EmailTemplate> templates = [SELECT Id,DeveloperName,HtmlValue,Subject FROM EmailTemplate WHERE DeveloperName = 'Email_For_New_QC_Request' LIMIT 1 ];

        if (templates.isEmpty()) {
            throw new AuraHandledException('QC notification email template was not found.');
        }
        EmailTemplate template = templates[0];
        String emailBody = template.HtmlValue;
        emailBody = emailBody.replace('{!Request_Count}',String.valueOf(requestsToInsert.size()));
        emailBody = emailBody.replace( '{!UNIT_ROWS}', unitRows);
        emailBody = emailBody.replace('{{JKP_LOGO_WHITE}}', jkpWhiteLogoUrl);
        emailBody = emailBody.replace('{{JKP_LOGO_BLUE}}', jkpBlueLogoUrl);
        System.debug('Final Email Subject: ' +( template.Subject != null? template.Subject : 'New QC Request (Unit-wise)') );
        Messaging.SingleEmailMessage email = new Messaging.SingleEmailMessage();
        email.setToAddresses(new List<String>{qcOwner.Email});
        email.setSubject( template.Subject != null? template.Subject:'New QC Request (Unit-wise)' );
        email.setHtmlBody(emailBody);
        System.debug('EMAIL TO: ' + qcOwner.Email);
        System.debug('EMAIL RECIPIENT NAME: ' +qcOwner.Name);

        // Sent from the verified Organization-Wide Address, not from whoever happened to press the
        // button. An email sent as the running user cannot be signed when that user's mailbox is on
        // a public service, and the QC manager's provider rejects it - which is why QA reported
        // never receiving this one. PartnerEmailSender falls back to the running user if the
        // address is missing or unverified, so a bad set-up still sends something.
        List<Messaging.SendEmailResult> results =
            PartnerEmailSender.send(new List<Messaging.SingleEmailMessage>{ email });
        for (Messaging.SendEmailResult result : results) {
            if (!result.isSuccess()) {
                String why = result.getErrors() != null && !result.getErrors().isEmpty()
                    ? result.getErrors()[0].getMessage() : 'unknown';
                System.debug(LoggingLevel.ERROR,
                    'QC request email to ' + qcOwner.Email + ' was not sent: ' + why);
            }
        }

        // The bell as well as the email. Email to the QC manager depends on their mail provider
        // accepting it; the in-app notification does not, so the manager is told either way.
        notifyQcManager(qcOwner.Id, requestsToInsert);
    }

    /**
     * In-app notification to the QC manager that work is waiting.
     *
     * Never lets a notification failure undo the QC Requests that were just created - being told
     * is less important than the records existing.
     */
    private static void notifyQcManager(Id qcManagerId, List<QC_Request__c> requests) {
        if (qcManagerId == null || requests == null || requests.isEmpty()) {
            return;
        }
        try {
            List<CustomNotificationType> types = [
                SELECT Id FROM CustomNotificationType
                WHERE DeveloperName = 'QC_Request_Raised' WITH SYSTEM_MODE LIMIT 1
            ];
            if (types.isEmpty()) {
                return;
            }
            Messaging.CustomNotification bell = new Messaging.CustomNotification();
            bell.setNotificationTypeId(types[0].Id);
            // One request: open it. Several: open the first, which is as close as a single
            // notification can get to a list.
            bell.setTargetId(requests[0].Id);
            bell.setTitle(requests.size() == 1
                ? 'New QC Request'
                : requests.size() + ' new QC Requests');
            bell.setBody(requests.size() == 1
                ? 'A unit is ready for Internal QC. Assign an inspection engineer.'
                : requests.size() + ' units are ready for Internal QC. Assign inspection engineers.');
            bell.send(new Set<String>{ String.valueOf(qcManagerId) });
        } catch (Exception notifyFailed) {
            System.debug(LoggingLevel.ERROR,
                'QC manager notification not sent: ' + notifyFailed.getMessage());
        }
    }
    

    /**
     * The parts of Marking Internal QC that must see past the running user's own record access.
     * A QC engineer does not own the unit or the QC manager's records, but marking Internal QC
     * is a controlled step of the flow, so these few operations run without sharing - and nothing
     * else in this class does. (An Apex inner class cannot hold static methods, so this is used
     * through an instance.)
     */
    private without sharing class Elevated {

        /** Bookings are Private and the engineer is not on their team, hence without sharing. */
        List<Opportunity> bookingsOnUnits(List<Id> unitIds) {
            return [
                SELECT Id, Unit__c
                FROM Opportunity
                WHERE Unit__c IN :unitIds AND StageName != :STAGE_CANCELLED
                WITH SYSTEM_MODE
                ORDER BY LastModifiedDate DESC
            ];
        }

        void save(List<SObject> records) {
            Database.update(records, AccessLevel.SYSTEM_MODE);
        }

        void create(List<SObject> records) {
            Database.insert(records, AccessLevel.SYSTEM_MODE);
        }
    }
}