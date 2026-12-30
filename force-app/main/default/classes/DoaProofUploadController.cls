/* Author      : Nazir_Patel
   Description : Controller for Payment Proof Upload LWC.
                 Closes the upload task cleanly and submits for Financial Approval.
*/
public without sharing class DoaProofUploadController {

    @AuraEnabled
    public static void updateTask(Id recordId, Id taskId, Id caseId) {
        try {
            // Unify whatever parameter name the LWC passed
            Id targetId = (recordId != null) ? recordId : (taskId != null ? taskId : caseId);

            if (targetId == null) {
                AuraHandledException e = new AuraHandledException('Record ID was not found or passed to the component.');
                e.setMessage('Record ID was not found or passed to the component.');
                throw e;
            }

            Id targetCaseId = null;
            String targetIdStr = String.valueOf(targetId);

            // 1. If called from Task (00T...)
            if (targetIdStr.startsWith('00T')) {
                Task t = [
                    SELECT Id, Status, WhatId, Subject 
                    FROM Task 
                    WHERE Id = :targetId 
                    LIMIT 1
                ];
                
                t.Status = 'Completed';
                update as system t;

                if (t.WhatId != null && String.valueOf(t.WhatId).startsWith('500')) {
                    targetCaseId = t.WhatId;
                }
            } 
            // 2. If called from Case (500...)
            else if (targetIdStr.startsWith('500')) {
                targetCaseId = targetId;

                List<Task> openProofTasks = [
                    SELECT Id, Status 
                    FROM Task 
                    WHERE WhatId = :targetCaseId 
                      AND Subject LIKE '%Upload Customer Proof%' 
                      AND Status != 'Closed' 
                      AND Status != 'Completed'
                ];
                for (Task t : openProofTasks) {
                    t.Status = 'Completed';
                }
                if (!openProofTasks.isEmpty()) {
                    update as system openProofTasks;
                }
            }

            // 3. Fire Dual Financial Approval on the Parent Case
            if (targetCaseId != null) {
                Case_DeedOfAssignment.submitForApproval(
                    targetCaseId, 
                    'Customer payment communication proof uploaded by Customer Service.'
                );
            }

        } catch (AuraHandledException ahe) {
            throw ahe;
        } catch (Exception ex) {
            System.debug(LoggingLevel.ERROR, 'Error in DoaProofUploadController.updateTask: ' + ex.getMessage());
            AuraHandledException ahe = new AuraHandledException(ex.getMessage());
            ahe.setMessage(ex.getMessage());
            throw ahe;
        }
    }
}