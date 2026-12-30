public class OpportunitySalesOrderCancellation {

    // Stage definition sets
    private static final Set<String> BEFORE_SPA_STAGES = new Set<String>{
        'Proposal/Quotation',
        'Negotiation',
        'Offer Letter and Deposit Collection',
        'SPA Creation',
        'SPA Signing'
    };

    private static final Set<String> AFTER_SPA_STAGES = new Set<String>{
        'Tranche Payment',
        'External QC',
        'Handover',
        'DLP-Active',
        'DLP-In-Progress',
        'Cancelled'
    };

    @AuraEnabled
    public static String createCancellationCase(Id opportunityId) {
        system.debug('Recieved Opp id ====>'+opportunityId);
        try {
            // 1. Fetch Opportunity with confirmed existing fields
            Opportunity opp = [
                SELECT Id, Name, StageName, Project__c, AccountId, ContactId, Unit__c
                FROM Opportunity 
                WHERE Id = :opportunityId 
                LIMIT 1
            ];
			system.debug('Opportunity Found ====>'+opp);
            // 2. Prevent duplicate active cancellation cases
            List<Case> existingCases = [
                SELECT Id, CaseNumber, Status 
                FROM Case 
                WHERE Opportunity__c = :opportunityId 
                  AND Type = 'Sale Order Cancellation' 
                  AND Status != 'Closed' 
                LIMIT 1
            ];
            	system.debug('existingCases Found ====>'+existingCases);
            if (!existingCases.isEmpty()) {
                throw new AuraHandledException('A Cancellation Case (#' + existingCases[0].CaseNumber + ') is already active for this Opportunity.');
            }

            // 3. Determine Before SPA vs After SPA based on StageName
            String spaTrack = 'Before SPA';
            if (AFTER_SPA_STAGES.contains(opp.StageName)) {
                spaTrack = 'After SPA';
            } else if (BEFORE_SPA_STAGES.contains(opp.StageName)) {
                spaTrack = 'Before SPA';
            }

            // 4. Create new Case (Using ONLY confirmed existing fields, NO RecordTypeId)
            Case newCase = new Case(
                Subject                     = 'Sale Order Cancellation - ' + opp.Name,
                Type                        = 'Sale Order Cancellation',
                Sales_Purchase_Agreement__c = spaTrack,
                SalesOrderCancellation__c   = 'Pending',
                Status                      = 'Working',
                Opportunity__c              = opp.Id,
                Project__c                  = opp.Project__c,
                AccountId                   = opp.AccountId,
                ContactId                   = opp.ContactId,
                Unit__c                     = opp.Unit__c,
                Description                 = 'Cancellation initiated from Opportunity. Detected Stage: ' + opp.StageName + ' (' + spaTrack + ').'
            );

            insert newCase;
system.debug('Cases are created ====>'+newCase);
            // Return new Case Id so LWC can navigate the user to it
            return newCase.Id;

        } catch (Exception ex) {
            throw new AuraHandledException(ex.getMessage());
        }
    }
}