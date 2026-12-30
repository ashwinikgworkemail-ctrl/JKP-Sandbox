public with sharing class ChecklistFormController {

    public class InspectionRow {
        @AuraEnabled public Id questionnaireId;
        @AuraEnabled public Id responseId;
        @AuraEnabled public Id parentQuestionId;

        @AuraEnabled public String section;
        @AuraEnabled public String category;
        @AuraEnabled public String item;
        @AuraEnabled public String question;
        @AuraEnabled public String questionType;
        @AuraEnabled public String rowNumber;
        @AuraEnabled public String rowType;
        @AuraEnabled public String unit;

        @AuraEnabled public Decimal quantity;
        @AuraEnabled public Decimal handedOverQuantity;
        @AuraEnabled public Decimal displayOrder;
        @AuraEnabled public Decimal roomOrder;
        @AuraEnabled public Decimal typeOrder;
        @AuraEnabled public Decimal categoryOrder;

        @AuraEnabled public String remarks;
        @AuraEnabled public Boolean completed;
        @AuraEnabled public Boolean answered;
        @AuraEnabled public Boolean internalQcCompleted;
        /** True once this line was ticked on a submitted inspection: it is read-only from then on. */
     //   @AuraEnabled public Boolean readOnly;
    }

    public class InspectionData {
        @AuraEnabled public String qcStage;
        @AuraEnabled public String projectName;
        @AuraEnabled public Id opportunityId;
        @AuraEnabled public String unitType;
        @AuraEnabled public String tower;
        @AuraEnabled public String level;
        @AuraEnabled public String unitName;
        @AuraEnabled public List<InspectionRow> rows;
    }

    /** The DLP step shown once every internal checklist line is ticked. */
    public class DlpDateWrapper {
        @AuraEnabled public Date dlpStartDate;
        @AuraEnabled public Date dlpEndDate;
        @AuraEnabled public Integer dlpWindowDays;
        @AuraEnabled public String unitName;
    }

    public class ResponseInput {
        @AuraEnabled public Id questionnaireId { get; set; }
        @AuraEnabled public Decimal handedOverQuantity { get; set; }
        @AuraEnabled public String remarks { get; set; }
        @AuraEnabled public Boolean completed { get; set; }
        @AuraEnabled public Boolean answered { get; set; }
        @AuraEnabled public Boolean internalQcCompleted { get; set; }
    }

    // ---------------------------------------------------------
    // GET INSPECTION DATA
    // ---------------------------------------------------------

    @AuraEnabled(cacheable=true)
    public static InspectionData getInspectionData(
        Id qcRequestId,
        String qcStage
    ) {
        if (qcRequestId == null) {
            throw new AuraHandledException('QC Request Id is required.');
        }

        QC_Request__c qc = [
            SELECT Id,
                QC_Request_Status__c,
                Opportunity__c,
                Opportunity__r.Project__c,
                Opportunity__r.Project__r.Name,
                Unit__c,
                Unit__r.Name,
                Unit__r.Unit_Type__c,
            	Unit__r.Floor__c,
                Unit__r.Floor__r.Name,
            	Unit__r.Floor__r.Block__c,
                Unit__r.Floor__r.Block__r.Name,
            	Unit__r.Floor__r.Block__r.Project__c,
            	Unit__r.Floor__r.Block__r.Project__r.Name
            FROM QC_Request__c
            WHERE Id = :qcRequestId
            LIMIT 1
        ];

        if (qc.Unit__c == null || qc.Unit__r.Floor__c == null || qc.Unit__r.Floor__r.Block__c == null || qc.Unit__r.Floor__r.Block__r.Project__c == null) {
            throw new AuraHandledException(
                'The selected unit is not assciated with a project.'
            );
        }

        if (String.isBlank(qc.Unit__r.Unit_Type__c)) {
            throw new AuraHandledException(
                'The tagged Unit does not have a Unit Type.'
            );
        }

        String normalizedStage = normalizeQcStage(qcStage);

        // Identify the active QC stage using the QC Request status. This was a second copy of the
        // same list of statuses, which is how it came to be missing one: it now asks the one
        // function, so the stage can never be decided two different ways in the same screen.
        normalizedStage = isExternalStage(qc.QC_Request_Status__c) ? 'External' : 'Internal';

        InspectionData result = new InspectionData();
        result.rows = new List<InspectionRow>();
        result.qcStage = normalizedStage;

        result.projectName = qc.Unit__r.Floor__r.Block__r.Project__r.Name;
        result.opportunityId = qc.Opportunity__c;
        result.unitName = qc.Unit__r.Name;
        result.unitType = qc.Unit__r.Unit_Type__c;
        result.tower = qc.Unit__r.Floor__r.Block__r.Name;
        result.level = qc.Unit__r.Floor__r.Name;

        Id projectId = qc.Unit__r.Floor__r.Block__r.Project__c;

        String safeUnitType =
            String.escapeSingleQuotes(result.unitType.trim());

        String questionnaireQuery =
            'SELECT Id, ' +
            'Item__c, ' +
            'Section__c, ' +
            'Question_Type__c, ' +
            'Question_Category__c, ' +
            'Question__c, ' +
            'Row_Number__c, ' +
            'Row_Type__c, ' +
            'Parent_Question__c, ' +
            'Item_Order__c, ' +
            'Type_Order__c, ' +
            'Category_Order__c, ' +
            'Display_Order__c, ' +
            'Unit__c, ' +
            'Quantity__c, ' +
            'Unit_Type__c ' +
            'FROM QC_Checklist_Questionnaire__c ' +
            'WHERE Is_Active__c = true ' +
            'AND Project__c = \'' +
            String.escapeSingleQuotes(String.valueOf(projectId)) +
            '\' ' +
            'AND Unit_Type__c INCLUDES (\'' +
            safeUnitType + '\') ' +
            'ORDER BY Item_Order__c ASC NULLS LAST, ' +
            'Type_Order__c ASC NULLS LAST, ' +
            'Category_Order__c ASC NULLS LAST, ' +
            'Display_Order__c ASC NULLS LAST, ' +
            'Id ASC';

        System.debug('questionnaireQuery ===> ' + questionnaireQuery);

        List<QC_Checklist_Questionnaire__c> questions =
            Database.query(questionnaireQuery);

        Set<Id> questionnaireIds = new Set<Id>();

        for (QC_Checklist_Questionnaire__c q : questions) {
            questionnaireIds.add(q.Id);
        }

        Map<Id, QC_Checklist_Responses__c> responseByQuestionnaire =
            new Map<Id, QC_Checklist_Responses__c>();

        if (!questionnaireIds.isEmpty()) {
            for (QC_Checklist_Responses__c savedResponse :
                    new Elevated().responsesFor(qcRequestId, questionnaireIds)) {
                responseByQuestionnaire.put(
                    savedResponse.QC_Checklist_Questionnaire__c,
                    savedResponse
                );
            }
        }

        for (QC_Checklist_Questionnaire__c q : questions) {
            InspectionRow row = new InspectionRow();

            row.questionnaireId = q.Id;
            row.parentQuestionId = q.Parent_Question__c;
            row.item = q.Item__c;
            row.section = String.isNotBlank(q.Section__c)
                ? q.Section__c
                : q.Item__c;

            row.questionType = q.Question_Type__c;
            row.category = q.Question_Category__c;
            row.question = q.Question__c;
            row.rowNumber = q.Row_Number__c;
            row.rowType = q.Row_Type__c;
            row.unit = q.Unit__c;
            row.quantity = q.Quantity__c;
            row.roomOrder = q.Item_Order__c;
            row.typeOrder = q.Type_Order__c;
            row.categoryOrder = q.Category_Order__c;
            row.displayOrder = q.Display_Order__c;

            row.completed = false;
            row.answered = false;
            row.remarks = '';
           // row.readOnly = false;

            QC_Checklist_Responses__c savedResponse =
                responseByQuestionnaire.get(q.Id);

            if (savedResponse != null) {
                row.responseId = savedResponse.Id;

                if (normalizedStage == 'External') {
                    row.handedOverQuantity =
                        savedResponse.External_Handed_Over_Quantity__c;

                    row.remarks = savedResponse.External_Remarks__c;
                    row.completed = savedResponse.External_Completed__c;
                    row.answered = savedResponse.External_Answered__c;

                    row.internalQcCompleted = savedResponse.completed__c;

                    // Ticked on a submitted External inspection: the engineer may not touch it again.
                   // row.readOnly = savedResponse.External_Qc_Request_Submitted__c == true;

                } else {
                    row.handedOverQuantity =
                        savedResponse.Handed_Over_Quantity__c;

                    row.remarks = savedResponse.Remarks__c;
                    row.completed = savedResponse.completed__c;

                    row.internalQcCompleted =
                        savedResponse.completed__c == true;

                    row.answered =
                        savedResponse.Internal_Answered__c == true ||
                        savedResponse.Handed_Over_Quantity__c != null ||
                        !String.isBlank(savedResponse.Remarks__c) ||
                        savedResponse.completed__c == true;

                    // Ticked on a submitted Internal inspection: the engineer may not touch it again.
                   // row.readOnly = savedResponse.Internal_QC_Request_Submitted__c == true;
                }
            }

            result.rows.add(row);
        }

        return result;
    }

    // ---------------------------------------------------------
    // SAVE RESPONSES
    // ACTION TYPES: SAVE, RECTIFICATION, PROCEED
    // ---------------------------------------------------------

    @AuraEnabled
    public static Boolean saveResponses(
        Id qcRequestId,
        List<ResponseInput> inputs,
        String qcStage,
        String actionType
    ) {
        if (String.isBlank(actionType)) {
            actionType = 'SAVE';
        }

        actionType = actionType.trim().toUpperCase();

        if (
            !new Set<String>{
                'SAVE',
                 'SUBMIT',
                'RECTIFICATION',
                'PROCEED'
            }.contains(actionType)
        ) {
            throw new AuraHandledException('Invalid QC action.');
        }

        if (qcRequestId == null) {
            throw new AuraHandledException('QC Request Id is required.');
        }

        if (inputs == null || inputs.isEmpty()) {
            return false;
        }

        String normalizedStage = normalizeQcStage(qcStage);

        QC_Request__c qc = [
            SELECT Id,
                OwnerId,
                Owner.Name,
                Owner.Email,
                Opportunity__c,
                Opportunity__r.Project__c,
                Unit__r.Unit_Type__c,
                Unit__r.Floor__c,
                Unit__r.Floor__r.Block__c,
                Unit__r.Floor__r.Block__r.Project__c,
                QC_Rework_Counter__c,
                Inspection_Engineer__c,
                QC_Request_Status__c,
                HandOver_Rework_Counter__c
            FROM QC_Request__c
            WHERE Id = :qcRequestId
            LIMIT 1
        ];

        Boolean externalStageAvailable = isExternalStage(qc.QC_Request_Status__c);

        if (
            normalizedStage == 'External' &&
            !externalStageAvailable
        ) {
            throw new AuraHandledException(
                'Internal QC must be completed before External QC.'
            );
        }

        // Determine active checklist using the QC Request status.
        // External QC remains External during rectification.
        normalizedStage = externalStageAvailable
            ? 'External'
            : 'Internal';

        Set<Id> questionnaireIds = new Set<Id>();

        for (ResponseInput inputRow : inputs) {
            if (inputRow.questionnaireId != null) {
                questionnaireIds.add(inputRow.questionnaireId);
            }
        }

        if (questionnaireIds.isEmpty()) {
            return false;
        }

        Map<Id, QC_Checklist_Questionnaire__c> validQuestions =
            new Map<Id, QC_Checklist_Questionnaire__c>([
                SELECT Id
                FROM QC_Checklist_Questionnaire__c
                WHERE Id IN :questionnaireIds
                AND Is_Active__c = true
                AND Project__c = :qc.Unit__r.Floor__r.Block__r.Project__c
                AND Unit_Type__c INCLUDES (:qc.Unit__r.Unit_Type__c)
            ]);

        Map<Id, QC_Checklist_Responses__c> existingByQuestion =new Map<Id, QC_Checklist_Responses__c>();

        for (QC_Checklist_Responses__c existingResponse :
                new Elevated().responsesFor(qcRequestId, questionnaireIds)) {
            existingByQuestion.put(existingResponse.QC_Checklist_Questionnaire__c, existingResponse );
        }

        List<QC_Checklist_Responses__c> responsesToSave = new List<QC_Checklist_Responses__c>();

        for (ResponseInput inputRow : inputs) {
            if ( inputRow.questionnaireId == null || !validQuestions.containsKey(inputRow.questionnaireId)) {
                continue;
            }

            QC_Checklist_Responses__c responseRecord =  existingByQuestion.get(inputRow.questionnaireId);

            if (responseRecord == null) {
                responseRecord = new QC_Checklist_Responses__c();
                responseRecord.QC_Checklist_Questionnaire__c = inputRow.questionnaireId;
                responseRecord.QC_Request__c = qcRequestId;
            }

            responseRecord.Response_Key__c =  String.valueOf(qcRequestId) + ':' + String.valueOf(inputRow.questionnaireId);

            if (normalizedStage == 'External') {
                // A line ticked on an earlier submitted inspection is settled. The rework is for
                // the lines that failed, so this one is never written again - not even by a draft.
                // if (responseRecord.External_Qc_Request_Submitted__c == true) {
                //     continue;
                // }
                responseRecord.External_Handed_Over_Quantity__c = inputRow.handedOverQuantity;
                responseRecord.External_Remarks__c = inputRow.remarks;
                responseRecord.External_Completed__c = inputRow.completed == true;
                responseRecord.External_Answered__c = inputRow.answered == true;
                // Submitting settles only what the engineer actually ticked. The rest stays open
                // so it can be worked again after the rectification.
                // if (actionType == 'SUBMIT' && inputRow.completed == true) {
                //     responseRecord.External_Qc_Request_Submitted__c = true;
                // }

            } else {
                // if (responseRecord.Internal_QC_Request_Submitted__c == true) {
                //     continue;
                // }
                responseRecord.Handed_Over_Quantity__c =  inputRow.handedOverQuantity;
                responseRecord.Remarks__c = inputRow.remarks;
                responseRecord.completed__c = inputRow.internalQcCompleted == true;
                responseRecord.Internal_Answered__c = inputRow.answered == true;
                // if (actionType == 'SUBMIT' && inputRow.internalQcCompleted == true) {
                //     responseRecord.Internal_QC_Request_Submitted__c = true;
                // }
            }
            responsesToSave.add(responseRecord);
        }

        // Nothing to WRITE is not nothing to DO. The screen submits and then immediately proceeds,
        // and the submit settles every external line it just ticked - so by the time PROCEED runs,
        // every row is skipped above and this list is always empty. Returning here skipped closing
        // the task, advancing the status to External QC Completed, raising Payment Clearance and
        // moving the booking to Handover, which is why the external lane could never finish.
        if (!responsesToSave.isEmpty()) {
            new Elevated().upsertResponses(responsesToSave);
        }

        // Files follow the checkboxes: removable while the checklist is only saved as a draft,
        // settled once it is submitted.
        if (actionType != 'SAVE') {
            lockChecklistFiles(qcRequestId, normalizedStage);
        }
        Boolean allCompleted = false;

        // -----------------------------------------------------
        // INTERNAL QC
        // -----------------------------------------------------

        if (normalizedStage == 'Internal') {
            allCompleted = true;
            for (ResponseInput inputRow : inputs) {
                if ( inputRow.questionnaireId != null && validQuestions.containsKey(inputRow.questionnaireId) &&
                    inputRow.internalQcCompleted != true ) {
                    allCompleted = false;
                    break;
                }
            }

            if (actionType == 'RECTIFICATION') {
                Integer currentCounter = qc.QC_Rework_Counter__c == null  ? 0 : qc.QC_Rework_Counter__c.intValue();
                qc.QC_Rework_Counter__c = currentCounter + 1;
                qc.QC_Request_Status__c ='Internal QC Rectification In-Progress';
                saveRequest(qc);
                // Send existing Internal QC rectification email.
                sendRectificationEmail(qc.Id);
            }

        }

        // -----------------------------------------------------
        // EXTERNAL QC
        // -----------------------------------------------------

        else if (normalizedStage == 'External') {
            allCompleted = true;

            for (ResponseInput inputRow : inputs) {
                if (
                    inputRow.questionnaireId != null &&
                    validQuestions.containsKey(inputRow.questionnaireId) &&
                    inputRow.completed != true
                ) {
                    allCompleted = false;
                    break;
                }
            }

            // Close existing External QC Inspection tasks only
            // when user explicitly chooses Proceed or Rectification.
            if (
                actionType == 'PROCEED' ||
                actionType == 'RECTIFICATION'
            ) {
                List<Task> externalTasksToClose = [
                    SELECT Id, Status
                    FROM Task
                    WHERE WhatId = :qc.Id
                    AND Subject = 'External QC Inspection'
                    AND IsClosed = false
                ];

                for (Task existingTask : externalTasksToClose) {
                    existingTask.Status = 'Completed';
                }

                if (!externalTasksToClose.isEmpty()) {
                    QCRequestTriggerHandler.taskClosedByAutomation = true;
                    try {
                        update externalTasksToClose;
                    } finally {
                        QCRequestTriggerHandler.taskClosedByAutomation = false;
                    }
                }
            }

            // -------------------------------------------------
            // EXTERNAL QC PROCEED
            // -------------------------------------------------

            if (actionType == 'PROCEED') {

                qc.QC_Request_Status__c = 'External QC Completed';
                saveRequest(qc);

                if (qc.Opportunity__c != null) {

                    List<User> financeUsers = [
                        SELECT Id, Name
                        FROM User
                        WHERE IsActive = true
                        AND UserRole.Name =
                            'Financial Controller – Property Group'
                        ORDER BY CreatedDate ASC
                        LIMIT 1
                    ];

                    if (financeUsers.isEmpty()) {
                        throw new AuraHandledException(
                            'No active user found with the role Financial Controller – Property Group.'
                        );
                    }

                    List<Task> existingTasks = [
                        SELECT Id
                        FROM Task
                        WHERE WhatId = :qc.Opportunity__c
                        AND Subject = 'Payment Clearance'
                        LIMIT 1
                    ];

                    if (existingTasks.isEmpty()) {

                        Task paymentTask = new Task();

                        paymentTask.Subject = 'Payment Clearance';
                        paymentTask.OwnerId = financeUsers[0].Id;
                        paymentTask.WhatId = qc.Opportunity__c;
                        paymentTask.Status = 'Not Started';
                        paymentTask.Priority = 'Normal';

                        insert paymentTask;
                    }

                    // Update Opportunity Stage, elevated: the person signing External QC off may not be on the booking's team.
                    new Elevated().save(new List<SObject>{
                        new Opportunity(Id = qc.Opportunity__c, StageName = 'Handover')
                    });
                }
            }

            // -------------------------------------------------
            // EXTERNAL QC RECTIFICATION
            // -------------------------------------------------

            else if (actionType == 'RECTIFICATION') {

                qc.QC_Request_Status__c =
                    'External QC Rectification In-Progress';

                Integer currentCounter =
                    qc.HandOver_Rework_Counter__c == null
                        ? 0
                        : qc.HandOver_Rework_Counter__c.intValue();

                qc.HandOver_Rework_Counter__c =
                    currentCounter + 1;

                saveRequest(qc);

                // The contractor has to be told what failed on an External rectification too -
                // only the Internal branch was doing it.
                sendRectificationEmail(qc.Id);

                if (qc.Opportunity__c != null) {

                    Opportunity opp = new Elevated().bookingById(qc.Opportunity__c);

                    // No Customer Handover Issue task on the booking any more - only the email.
                    if (opp.CS_Member__c != null) {
                        sendCustomerHandoverIssueEmail(qc.Id);
                    }

                    // No new External QC Inspection task here: the open one was closed above, and
                    // the next is raised by QCRequestTriggerHandler once the QC Manager moves the
                    // request back to External QC Ready for Inspection.
                }
            }

            // SAVE does not change External QC status or tasks.
        }

        return allCompleted;
    }

    // ---------------------------------------------------------
    // NORMALIZE QC STAGE
    // ---------------------------------------------------------

    /**
     * Whether the External checklist is the active one for a request.
     *
     * Note the first status: the external stage opens at **Internal QC Completed**, so the name
     * does not begin with "External". Anything deciding "is this external?" must call this, not
     * read the status text.
     */
    private static Boolean isExternalStage(String status) {
        return status == 'Internal QC Completed'
            // Added with the status fix: once the VPL step raises the external inspection the
            // request moves to "External QC Ready for Inspection". Without this line the external
            // form would read that request as an INTERNAL one - no site visit prompt, the external
            // checklist drawn as internal, and the stage tag on its uploads wrong.
            || status == 'External QC Ready for Inspection'
            || status == 'External QC Rectification In-Progress'
            || status == 'External QC Completed';
    }

    private static String normalizeQcStage(String qcStage) {

        String stage = String.isBlank(qcStage)
            ? 'Internal'
            : qcStage.trim();

        if (
            stage.equalsIgnoreCase('Internal') ||
            stage.equalsIgnoreCase('Internal QC')
        ) {
            return 'Internal';
        }

        if (
            stage.equalsIgnoreCase('External') ||
            stage.equalsIgnoreCase('External QC')
        ) {
            return 'External';
        }

        throw new AuraHandledException(
            'QC Stage must be Internal or External.'
        );
    }

    // ---------------------------------------------------------
    // DLP DATES AND INTERNAL QC COMPLETION
    // ---------------------------------------------------------

    /** DLP Start Date is proposed this many days out; the engineer can change it. */
    private static final Integer DLP_START_OFFSET_DAYS = 15;

    /**
     * The DLP dates proposed when Internal QC is completed.
     *
     * DLP dates belong to the UNIT, sold or not. A unit that already carries them (a second
     * inspection of the same unit) shows its own; otherwise they are proposed from the Block's
     * DLP window. Read in system mode: the engineer need not have access to the unit's Block.
     */
    @AuraEnabled
    public static DlpDateWrapper getDlpDatePreview(Id qcRequestId) {

        if (qcRequestId == null) {
            throw new AuraHandledException('QC Request Id is required.');
        }
        Unit__c unit = new Elevated().unitOfRequest(qcRequestId);

        Decimal dlpWindow = unit.Floor__r?.Block__r?.DLP_Window__c;
        if (dlpWindow == null || dlpWindow < 0) {
            throw new AuraHandledException(
                'Please configure a valid DLP Window on the Block.'
            );
        }

        DlpDateWrapper result = new DlpDateWrapper();
        result.unitName = unit.Name;
        result.dlpWindowDays = dlpWindow.intValue();
        if (unit.DLP_Start_Date__c != null && unit.DLP_End_Date__c != null) {
            result.dlpStartDate = unit.DLP_Start_Date__c;
            result.dlpEndDate = unit.DLP_End_Date__c;
        } else {
            result.dlpStartDate = Date.today().addDays(DLP_START_OFFSET_DAYS);
            result.dlpEndDate = result.dlpStartDate.addDays(result.dlpWindowDays);
        }
        return result;
    }

    /**
     * Complete Internal QC and save the DLP dates on the unit.
     *
     * Internal QC belongs to the unit, so nothing here touches a booking directly. The unit's
     * trigger copies the DLP dates to its active bookings (UnitDlpSync), QC Requests read them by
     * formula, and this request's trigger ticks Internal QC Done on the unit. External QC starts
     * later from the booking's Start External QC (ExternalQcStartController).
     */
    @AuraEnabled
    public static void completeInternalQc(Id qcRequestId, Date dlpStartDate, Date dlpEndDate) {

        if (qcRequestId == null) {
            throw new AuraHandledException('QC Request Id is required.');
        }
        if (dlpStartDate == null || dlpEndDate == null) {
            throw new AuraHandledException('Please enter both DLP dates.');
        }
        if (dlpEndDate < dlpStartDate) {
            throw new AuraHandledException('DLP End Date cannot be earlier than DLP Start Date.');
        }

        QC_Request__c qc = [
            SELECT Id,
                QC_Request_Status__c
            FROM QC_Request__c
            WHERE Id = :qcRequestId
            LIMIT 1
            FOR UPDATE
        ];

        Elevated helper = new Elevated();
        Unit__c unit = helper.unitOfRequest(qcRequestId);

        // The engineer does not own the unit, so it is written in system mode.
        Unit__c dates = new Unit__c(Id = unit.Id, DLP_Start_Date__c = dlpStartDate, DLP_End_Date__c = dlpEndDate);
        // Dates already on the unit (a reworked unit) being changed here count as an override, which
        // needs a reason (BRD QC 13.8, validation DLP_Date_Change_Needs_Reason). The popup is the
        // place the engineer confirms them (D-17), so that is the reason, stamped with the moment.
        Boolean hadDates = unit.DLP_Start_Date__c != null || unit.DLP_End_Date__c != null;
        if (hadDates && (unit.DLP_Start_Date__c != dlpStartDate || unit.DLP_End_Date__c != dlpEndDate)) {
            dates.DLP_Override_Reason__c = 'Confirmed at Internal QC completion on '
                + System.now().format('dd/MM/yyyy HH:mm:ss');
        }
        helper.save(new List<SObject>{ dates });

        qc.QC_Request_Status__c = 'Internal QC Completed';
        // Elevated lifts sharing and permissions, not triggers - the status guard still runs on
        // this save, so it is told the status is ours.
        QCRequestTriggerHandler.statusSetByAutomation = true;
        try {
            helper.save(new List<SObject>{ qc });
        } finally {
            QCRequestTriggerHandler.statusSetByAutomation = false;
        }
    }

    // ---------------------------------------------------------
    // INTERNAL QC RECTIFICATION EMAIL
    // ---------------------------------------------------------

    @TestVisible
    private static void sendRectificationEmail(Id qcRequestId) {

        QC_Request__c qc = [
            SELECT Id,
                Name,
                OwnerId,
                QC_Request_Status__c,
                Opportunity__c,
                Opportunity__r.Project__c,
                Opportunity__r.Project__r.Name,
                Unit__c,
                Unit__r.Name,
                Unit__r.Unit_Type__c,
            	Unit__r.Floor__c,
                Unit__r.Floor__r.Name,
            	Unit__r.Floor__r.Block__c,
                Unit__r.Floor__r.Block__r.Name,
            	Unit__r.Floor__r.Block__r.Project__c,
            	Unit__r.Floor__r.Block__r.Project__r.Name

            FROM QC_Request__c
            WHERE Id = :qcRequestId
            LIMIT 1
        ];

        if (qc.Unit__c == null || qc.Unit__r.Floor__c == null || qc.Unit__r.Floor__r.Block__c == null || qc.Unit__r.Floor__r.Block__r.Project__c == null) {
            System.debug(
                'The unit for QC Request: ' + qc.Name + ' is not associated with any project!'
            );
            return;
        }

        Id projectId = qc.Unit__r.Floor__r.Block__r.Project__c;

        // The QC Manager is always copied in: the Senior Manager QA (by role), and the request's
        // owner as well when that is someone else. A missing address no longer stops the mail -
        // the contractors still have to hear about the rectification.
        Id qcManagerId = qcManagerOrOwner(qc);
        Map<Id, User> ccUsers = new Map<Id, User>([
            SELECT Id, Name, Email FROM User
            WHERE Id IN :new Set<Id>{ qcManagerId, qc.OwnerId } AND IsActive = true
            WITH SYSTEM_MODE
        ]);
        String qcManagerName = ccUsers.containsKey(qcManagerId) ? ccUsers.get(qcManagerId).Name : '';
        List<String> ccAddresses = new List<String>();
        for (User ccUser : ccUsers.values()) {
            if (String.isNotBlank(ccUser.Email) && !ccAddresses.contains(ccUser.Email)) {
                ccAddresses.add(ccUser.Email);
            }
        }
        if (ccAddresses.isEmpty()) {
            System.debug(LoggingLevel.WARN, 'No QC Manager address to copy for ' + qc.Name);
        }

        List<Contractor_Detail__c> contractors = [
            SELECT Id, Name, Email__c
            FROM Contractor_Detail__c
            WHERE Project__c = :projectId
            AND Email__c != null
        ];

        if (contractors.isEmpty()) {
            System.debug(
                'No contractors found for Project: ' + projectId
            );
            return;
        }

        Map<String, ContentAsset> logoAssetsMap =
            new Map<String, ContentAsset>();

        for (ContentAsset asset : [
            SELECT Id, DeveloperName
            FROM ContentAsset
            WHERE DeveloperName IN ('Logo_White', 'Logo_Blue')
            WITH SYSTEM_MODE
        ]) {
            logoAssetsMap.put(asset.DeveloperName, asset);
        }

        String orgId = UserInfo.getOrganizationId();

        String orgDomainUrl =
            URL.getOrgDomainUrl().toExternalForm();

        String jkpWhiteLogoUrl = '';
        String jkpBlueLogoUrl = '';

        if (logoAssetsMap.containsKey('Logo_White')) {
            jkpWhiteLogoUrl =
                orgDomainUrl +
                '/file-asset-public/Logo_White?oid=' + orgId;
        }

        if (logoAssetsMap.containsKey('Logo_Blue')) {
            jkpBlueLogoUrl =
                orgDomainUrl +
                '/file-asset-public/Logo_Blue?oid=' + orgId;
        }

        String baseUrl = URL.getOrgDomainUrl().toExternalForm();

        String qcRequestUrl =
            baseUrl +
            '/lightning/r/QC_Request__c/' +
            qc.Id +
            '/view';

        // From the unit, like the contractor list above: a unit with no booking has no
        // Opportunity__r, and reading the project through it threw before the mail went out.
        String projectName =
            qc.Unit__r.Floor__r.Block__r.Project__r.Name;

        String unitName =
            qc.Unit__r != null ? qc.Unit__r.Name : '';

        List<EmailTemplate> templates = [
            SELECT Id, DeveloperName, HtmlValue, Subject
            FROM EmailTemplate
            WHERE DeveloperName = 'Email_For_QC_Rectification'
            LIMIT 1
        ];

        if (templates.isEmpty()) {
            System.debug(
                'QC Rectification email template not found.'
            );
            return;
        }

        EmailTemplate template = templates[0];

        if (String.isBlank(template.HtmlValue)) {
            System.debug('Email template HTML body is empty.');
            return;
        }

        // The unticked checklist points as a PDF table - the same lines the engineer saw as "not
        // ticked". A PDF that fails to render must not stop the contractors being told.
        QcRectificationPdf.Result pdf;
        try {
            pdf = QcRectificationPdf.build(qc.Id);
        } catch (Exception pdfFailed) {
            System.debug(LoggingLevel.ERROR,
                'Rectification PDF not built for ' + qc.Name + ': ' + pdfFailed.getMessage());
        }

        // Nothing is attached to the email: the PDF and the photos and documents uploaded on this
        // stage's checklist all go as public links in the body. Once an email's attachments pass
        // 3 MB, Salesforce sends every one of them as an HTML page linking into Salesforce, which
        // a contractor cannot open - QA's "</>" attachments. Links work at any size.
        ContentVersion pdfFile;
        List<ContentVersion> checklistFiles = new List<ContentVersion>();
        Map<Id, String> urlByVersion = new Map<Id, String>();
        try {
            if (pdf != null) {
                pdfFile = savePointsPdf(qc.Id, pdf);
            }
            checklistFiles = checklistFileVersions(qc.Id, stageOf(qc.QC_Request_Status__c));
            List<ContentVersion> toShare = new List<ContentVersion>(checklistFiles);
            if (pdfFile != null) {
                toShare.add(0, pdfFile);
            }
            urlByVersion = publicLinks(toShare);
        } catch (Exception filesFailed) {
            System.debug(LoggingLevel.ERROR,
                'Rectification files not linked for ' + qc.Name + ': ' + filesFailed.getMessage());
        }
        String fileLinks = fileLinksHtml(pdfFile, checklistFiles, urlByVersion);

        // Only if the PDF could not be linked is it attached instead. On its own it is small, far
        // under the 3 MB at which Salesforce would turn it into a link page.
        Messaging.EmailFileAttachment pointsPdf;
        if (pdf != null && (pdfFile == null || !urlByVersion.containsKey(pdfFile.Id))) {
            pointsPdf = new Messaging.EmailFileAttachment();
            pointsPdf.setFileName(pdf.fileName);
            pointsPdf.setContentType('application/pdf');
            pointsPdf.setBody(pdf.body);
        }

        // One email to every contractor of the project together, not a separate copy each.
        List<String> contractorAddresses = new List<String>();
        List<String> contractorNames = new List<String>();
        for (Contractor_Detail__c contractor : contractors) {
            if (String.isBlank(contractor.Email__c)) {
                continue;
            }
            String address = contractor.Email__c.trim();
            if (!contractorAddresses.contains(address)) {
                contractorAddresses.add(address);
            }
            if (String.isNotBlank(contractor.Name) && !contractorNames.contains(contractor.Name)) {
                contractorNames.add(contractor.Name);
            }
        }
        if (contractorAddresses.isEmpty()) {
            return;
        }
        // Someone already on the To line is not copied in as well.
        List<String> copyTo = new List<String>();
        for (String ccAddress : ccAddresses) {
            if (!contractorAddresses.contains(ccAddress)) {
                copyTo.add(ccAddress);
            }
        }

        String emailBody = template.HtmlValue;

        emailBody = emailBody.replace(
            '{{CONTRACTOR_NAME}}',
            greetingFor(contractorNames)
        );

        // Links to the files too large to attach. A template without the place for them gets
        // the block just above its footer.
        if (emailBody.contains('{{FILE_LINKS}}')) {
            emailBody = emailBody.replace('{{FILE_LINKS}}', fileLinks);
        } else if (String.isNotBlank(fileLinks) && emailBody.contains('<!-- FOOTER -->')) {
            emailBody = emailBody.replace('<!-- FOOTER -->',
                '<tr><td style="padding:0 30px 20px 30px;">' + fileLinks + '</td></tr><!-- FOOTER -->');
        }

        emailBody = emailBody.replace(
            '{{QC_REQUEST_NAME}}',
            qc.Name
        );

        // Internal or External, from the request's status - the same mail goes out for both.
        emailBody = emailBody.replace(
            '{{QC_STAGE}}',
            stageOf(qc.QC_Request_Status__c)
        );

        emailBody = emailBody.replace(
            '{{PROJECT_NAME}}',
            projectName == null ? '' : projectName
        );

        emailBody = emailBody.replace(
            '{{UNIT_NAME}}',
            unitName
        );

        emailBody = emailBody.replace(
            '{{QC_MANAGER_NAME}}',
            qcManagerName
        );

        emailBody = emailBody.replace(
            '{{QC_REQUEST_URL}}',
            qcRequestUrl
        );

        emailBody = emailBody.replace(
            '{{JKP_LOGO_WHITE}}',
            jkpWhiteLogoUrl
        );

        emailBody = emailBody.replace(
            '{{JKP_LOGO_BLUE}}',
            jkpBlueLogoUrl
        );

        String emailSubject = template.Subject != null
            ? template.Subject
            : 'QC Rectification Required';

        emailSubject = emailSubject.replace(
            '{{QC_REQUEST_NAME}}',
            qc.Name
        );

        Messaging.SingleEmailMessage email =
            new Messaging.SingleEmailMessage();

        email.setToAddresses(contractorAddresses);

        // CC the QC Manager.
        if (!copyTo.isEmpty()) {
            email.setCcAddresses(copyTo);
        }
        // Sent from the shared organization address, so a contractor's reply is pointed back at
        // the QC Manager rather than at that mailbox.
        if (ccUsers.containsKey(qcManagerId) && String.isNotBlank(ccUsers.get(qcManagerId).Email)) {
            email.setReplyTo(ccUsers.get(qcManagerId).Email);
        }
        if (pointsPdf != null) {
            email.setFileAttachments(new List<Messaging.EmailFileAttachment>{ pointsPdf });
        }

        email.setSubject(emailSubject);
        email.setHtmlBody(emailBody);
        email.setSaveAsActivity(false);

        System.debug('Contractor Emails: ' + String.join(contractorAddresses, ', '));
        System.debug('QC Manager CC: ' + String.join(copyTo, ', '));

        // Sent from the verified Organization-Wide Email Address (PartnerEmailSender), not as the
        // running user. Sent as the engineer, a Gmail-hosted address could not be signed by
        // Salesforce, so the receiving servers dropped the mail even though Salesforce reported it
        // sent - no contractor and no QC Manager ever received it.
        List<Messaging.SendEmailResult> results = PartnerEmailSender.send(
            new List<Messaging.SingleEmailMessage>{ email }
        );
        for (Messaging.SendEmailResult result : results) {
            if (result.isSuccess()) {
                System.debug('Rectification email sent successfully.');
            } else {
                for (Messaging.SendEmailError err : result.getErrors()) {
                    System.debug('Email failed: ' + err.getMessage());
                }
            }
        }
    }

    /**
     * The greeting of an email that goes to every contractor at once: "A", "A and B",
     * "A, B and C". With no names on file, "Contractor".
     */
    public static String greetingFor(List<String> names) {
        if (names == null || names.isEmpty()) {
            return 'Contractor';
        }
        if (names.size() == 1) {
            return names[0];
        }
        List<String> allButLast = new List<String>();
        for (Integer i = 0; i < names.size() - 1; i++) {
            allButLast.add(names[i]);
        }
        return String.join(allButLast, ', ') + ' and ' + names[names.size() - 1];
    }

    // ---------------------------------------------------------
    // EXTERNAL QC CUSTOMER HANDOVER ISSUE EMAIL
    // ---------------------------------------------------------

    public static void sendCustomerHandoverIssueEmail(
        Id qcRequestId
    ) {

        if (qcRequestId == null) {
            return;
        }

        QC_Request__c qc = [
            SELECT Id,
                Name,
                OwnerId,
                Owner.Name,
                Owner.Email,
                HandOver_Rework_Counter__c,
                Unit__c,
                Unit__r.Name,
                Opportunity__c,
                Opportunity__r.Name,
                Opportunity__r.Account.Name,
                Opportunity__r.Project__r.Name,
                Opportunity__r.CS_Member__r.Name
            FROM QC_Request__c
            WHERE Id = :qcRequestId
            LIMIT 1
        ];

        if (String.isBlank(qc.Owner.Email)) {
            throw new AuraHandledException(
                'QC Request owner email address was not found.'
            );
        }

        Map<String, ContentAsset> logoAssetsMap =
            new Map<String, ContentAsset>();

        for (ContentAsset asset : [
            SELECT Id, DeveloperName
            FROM ContentAsset
            WHERE DeveloperName IN ('Logo_White', 'Logo_Blue')
            WITH SYSTEM_MODE
        ]) {
            logoAssetsMap.put(asset.DeveloperName, asset);
        }

        String orgId = UserInfo.getOrganizationId();

        String orgDomainUrl =
            URL.getOrgDomainUrl().toExternalForm();

        String jkpWhiteLogoUrl = '';
        String jkpBlueLogoUrl = '';

        if (logoAssetsMap.containsKey('Logo_White')) {
            jkpWhiteLogoUrl =
                orgDomainUrl +
                '/file-asset-public/Logo_White?oid=' + orgId;
        }

        if (logoAssetsMap.containsKey('Logo_Blue')) {
            jkpBlueLogoUrl =
                orgDomainUrl +
                '/file-asset-public/Logo_Blue?oid=' + orgId;
        }

        // Null-safe all the way: a request with no booking has no Opportunity__r at all.
        String projectName =
            qc.Opportunity__r?.Project__r != null
                ? qc.Opportunity__r.Project__r.Name
                : '';

        String unitName =
            qc.Unit__r != null
                ? qc.Unit__r.Name
                : '';

        String customerName =
            qc.Opportunity__r?.Account != null
                ? qc.Opportunity__r.Account.Name
                : '';

        String csMemberName =
            qc.Opportunity__r?.CS_Member__r != null
                ? qc.Opportunity__r.CS_Member__r.Name
                : '';

        String reworkCounter =
            qc.HandOver_Rework_Counter__c == null
                ? '0'
                : String.valueOf(qc.HandOver_Rework_Counter__c);

        String baseUrl =
            URL.getOrgDomainUrl().toExternalForm();

        String qcRequestUrl =
            baseUrl +
            '/lightning/r/QC_Request__c/' +
            qc.Id +
            '/view';

        List<EmailTemplate> templates = [
            SELECT Id, DeveloperName, HtmlValue, Subject
            FROM EmailTemplate
            WHERE DeveloperName =
                'Email_For_Customer_Handover_Issue'
            LIMIT 1
        ];

        if (templates.isEmpty()) {
            throw new AuraHandledException(
                'Customer Handover Issue email template was not found.'
            );
        }

        EmailTemplate template = templates[0];

        String emailBody = template.HtmlValue;

        if (String.isBlank(emailBody)) {
            throw new AuraHandledException(
                'Customer Handover Issue email template HTML is empty.'
            );
        }

        emailBody = emailBody.replace(
            '{{RECIPIENT_NAME}}',
            qc.Owner.Name
        );

        emailBody = emailBody.replace(
            '{{QC_REQUEST_NAME}}',
            qc.Name
        );

        emailBody = emailBody.replace(
            '{{PROJECT_NAME}}',
            projectName
        );

        emailBody = emailBody.replace(
            '{{UNIT_NAME}}',
            unitName
        );

        emailBody = emailBody.replace(
            '{{CUSTOMER_NAME}}',
            customerName
        );

        emailBody = emailBody.replace(
            '{{CS_MEMBER_NAME}}',
            csMemberName
        );

        emailBody = emailBody.replace(
            '{{HANDOVER_REWORK_COUNTER}}',
            reworkCounter
        );

        emailBody = emailBody.replace(
            '{{QC_REQUEST_URL}}',
            qcRequestUrl
        );

        emailBody = emailBody.replace(
            '{{JKP_LOGO_WHITE}}',
            jkpWhiteLogoUrl
        );

        emailBody = emailBody.replace(
            '{{JKP_LOGO_BLUE}}',
            jkpBlueLogoUrl
        );

        Messaging.SingleEmailMessage email =
            new Messaging.SingleEmailMessage();

        email.setToAddresses(
            new List<String>{ qc.Owner.Email }
        );

        email.setSubject(
            template.Subject != null
                ? template.Subject
                : 'Customer Handover Issue - QC Rectification Required'
        );

        email.setHtmlBody(emailBody);
        email.setSaveAsActivity(false);

        // From the Organization-Wide Email Address, like the rectification email - see there.
        PartnerEmailSender.send(
            new List<Messaging.SingleEmailMessage>{ email }
        );

        System.debug(
            'Customer Handover Issue email sent to: ' +
            qc.Owner.Email
        );
    }

    // ---------------------------------------------------------
    // CLOSE TASK
    // ---------------------------------------------------------

    @AuraEnabled
    public static void closeTask(Id taskId) {

        if (taskId == null) {
            throw new AuraHandledException('Task Id is required.');
        }

        List<Task> visibleTasks = [
            SELECT Id, Status
            FROM Task
            WHERE Id = :taskId
            WITH USER_MODE
            LIMIT 1
        ];

        if (visibleTasks.isEmpty()) {
            throw new AuraHandledException(
                'Task could not be found or you do not have access to it.'
            );
        }

        Task taskToClose = visibleTasks[0];

        if (taskToClose.Status != 'Completed') {
            taskToClose.Status = 'Completed';

            // This IS the Next Action screen, so the guard that refuses a hand close stands aside.
            // Without this the guard rejects the very task the screen just finished - and the LWC
            // logs that failure to the console instead of showing it, so the inspector sees a
            // success toast and the task silently stays open.
            QCRequestTriggerHandler.taskClosedByAutomation = true;
            try {
                Database.update(
                    taskToClose,
                    AccessLevel.USER_MODE
                );
            } finally {
                QCRequestTriggerHandler.taskClosedByAutomation = false;
            }
        }
    }

    /**
     * The few operations that have to see past the running user's own record access. A QC engineer
     * owns the inspection but is not on the booking's team, so reading or moving the booking has to
     * run without sharing. This class is API 68, where SOQL and DML default to USER mode and user
     * mode re-applies sharing on its own - so each statement states system mode as well.
     * (An Apex inner class cannot hold static methods, so this is used through an instance.)
     */
    private without sharing class Elevated {

        Opportunity bookingById(Id bookingId) {
            List<Opportunity> found = [
                SELECT Id, CS_Member__c FROM Opportunity WHERE Id = :bookingId
                WITH SYSTEM_MODE LIMIT 1
            ];
            return found.isEmpty() ? null : found[0];
        }

        void save(List<SObject> records) {
            Database.update(records, AccessLevel.SYSTEM_MODE);
        }

        void create(List<SObject> records) {
            Database.insert(records, AccessLevel.SYSTEM_MODE);
        }

        /** The request's unit with its DLP dates and Block window. */
        Unit__c unitOfRequest(Id qcRequestId) {
            List<QC_Request__c> found = [
                SELECT Unit__c FROM QC_Request__c WHERE Id = :qcRequestId WITH SYSTEM_MODE LIMIT 1
            ];
            if (found.isEmpty() || found[0].Unit__c == null) {
                throw new AuraHandledException('This QC Request has no unit, so the DLP dates cannot be saved.');
            }
            return [
                SELECT Id, Name, DLP_Start_Date__c, DLP_End_Date__c, Floor__r.Block__r.DLP_Window__c
                FROM Unit__c WHERE Id = :found[0].Unit__c WITH SYSTEM_MODE LIMIT 1
            ];
        }

        /**
         * The checklist answers of one request.
         *
         * QC_Checklist_Responses__c is Private and nothing shares it, so the answers belong to
         * whoever generated them - never to the engineer sent to do the inspection. Both callers
         * read the QC Request itself in user mode first, so the person has already been proven
         * to have access to the request these answers hang off.
         */
        List<QC_Checklist_Responses__c> responsesFor(Id qcRequestId, Set<Id> questionnaireIds) {
            return [
                SELECT Id,
                    QC_Checklist_Questionnaire__c,
                    QC_Request__c,
                    Handed_Over_Quantity__c,
                    Remarks__c,
                    completed__c,
                    Internal_Answered__c,
                    // Internal_QC_Request_Submitted__c,
                    // External_Qc_Request_Submitted__c,
                    External_Handed_Over_Quantity__c,
                    External_Remarks__c,
                    External_Completed__c,
                    External_Answered__c
                FROM QC_Checklist_Responses__c
                WHERE QC_Request__c = :qcRequestId
                AND QC_Checklist_Questionnaire__c IN :questionnaireIds
                WITH SYSTEM_MODE
            ];
        }

        void upsertResponses(List<QC_Checklist_Responses__c> records) {
            Database.upsert(records, QC_Checklist_Responses__c.Response_Key__c,
                            AccessLevel.SYSTEM_MODE);
        }
    }

    // =====================================================================================
    // EXTERNAL QC SITE VISIT
    // =====================================================================================

    /** What the screen needs to know before it decides whether to ask for a site visit date. */
    public class SiteVisitView {
        @AuraEnabled public Boolean isExternal;
        @AuraEnabled public Boolean alreadyBooked;
        @AuraEnabled public Datetime siteVisitDateTime;
        /**
         * A re-inspection after External rectification, with no visit booked for it yet. The
         * screen offers the booking again, but - unlike the first one - it may be skipped.
         */
        @AuraEnabled public Boolean rebookOffered;
    }

    private static final String EXTERNAL_TASK_SUBJECT = 'External QC Inspection';
    private static final String EXTERNAL_VISIT_PURPOSE = 'External QC inspection';

    @AuraEnabled(cacheable=true)
    public static SiteVisitView getSiteVisit(Id qcRequestId) {
        SiteVisitView view = new SiteVisitView();
        view.isExternal = false;
        view.alreadyBooked = false;
        view.rebookOffered = false;
        if (qcRequestId == null) {
            return view;
        }
        QC_Request__c qc = [
            SELECT Id, QC_Request_Status__c, Site_Visit_Date_Time__c, HandOver_Rework_Counter__c,
                   Opportunity__c
            FROM QC_Request__c WHERE Id = :qcRequestId LIMIT 1
        ];
        view.isExternal = isExternalStage(qc.QC_Request_Status__c);
        view.siteVisitDateTime = qc.Site_Visit_Date_Time__c;
        view.alreadyBooked = qc.Site_Visit_Date_Time__c != null;
        view.rebookOffered = view.isExternal
            && view.alreadyBooked
            && qc.QC_Request_Status__c == 'External QC Ready for Inspection'
            && qc.HandOver_Rework_Counter__c != null && qc.HandOver_Rework_Counter__c > 0
            && !visitBookedThisRound(qc);
        return view;
    }

    /**
     * Whether a site visit has been booked for the External QC round now under way.
     *
     * A round starts with its External QC Inspection task - the first from the VPL step, each
     * later one when the QC Manager sends the request back for re-inspection - so a visit created
     * at or after the newest such task belongs to this round. Read in system mode: the CS member
     * may not see every visit or task on the booking.
     */
    private static Boolean visitBookedThisRound(QC_Request__c qc) {
        if (qc.Opportunity__c == null) {
            return qc.Site_Visit_Date_Time__c != null;
        }
        // Other_Purpose_of_Visit__c is a text area, which SOQL cannot filter on, so the picklist
        // narrows the query and the text is checked here.
        Datetime latestVisit;
        for (Visit__c visit : [
            SELECT CreatedDate, Other_Purpose_of_Visit__c FROM Visit__c
            WHERE Opportunity__c = :qc.Opportunity__c AND Purpose_Of_Visit__c = 'Other'
            WITH SYSTEM_MODE
            ORDER BY CreatedDate DESC LIMIT 50
        ]) {
            if (visit.Other_Purpose_of_Visit__c == EXTERNAL_VISIT_PURPOSE) {
                latestVisit = visit.CreatedDate;
                break;
            }
        }
        if (latestVisit == null) {
            return false;
        }
        List<Task> rounds = [
            SELECT CreatedDate FROM Task
            WHERE WhatId = :qc.Id AND Subject = :EXTERNAL_TASK_SUBJECT
            WITH SYSTEM_MODE
            ORDER BY CreatedDate DESC LIMIT 1
        ];
        return rounds.isEmpty() || latestVisit >= rounds[0].CreatedDate;
    }

    /**
     * Books the external site visit and tells everyone who has to be there: the customer, the CS
     * member and the inspection engineer. Only then does the external checklist open.
     * A notification failure must not lose the booked date, so the date is saved first.
     */
    @AuraEnabled
    public static void saveSiteVisit(Id qcRequestId, Datetime siteVisitDateTime) {
        if (qcRequestId == null) {
            throw new AuraHandledException('QC Request Id is required.');
        }
        if (siteVisitDateTime == null) {
            throw new AuraHandledException('Please choose the site visit date and time.');
        }
        if (siteVisitDateTime < System.now()) {
            throw new AuraHandledException('The site visit cannot be booked in the past.');
        }

        QC_Request__c qc = [
            SELECT Id, Name, QC_Request_Status__c, Site_Visit_Date_Time__c,
                   Inspection_Engineer__c, Inspection_Engineer__r.Name, Inspection_Engineer__r.Email,
                   CS_Member__c, CS_Member__r.Name, CS_Member__r.Email,
                   Unit__r.Name, Unit__r.Unit_Name_Code__c,
                   Opportunity__c, Opportunity__r.CS_Member__c,
                   Opportunity__r.CS_Member__r.Name, Opportunity__r.CS_Member__r.Email,
                   Opportunity__r.Account.Name, Opportunity__r.Account.Email__c,
                   Opportunity__r.AccountId, Opportunity__r.ContactId, Opportunity__r.Project__c,
                   Unit__c, Unit__r.Floor__r.Block__r.Project__c,
                   Unit__r.Floor__r.Block__r.Project__r.Name
            FROM QC_Request__c WHERE Id = :qcRequestId LIMIT 1
        ];

        Boolean newRound = qc.Opportunity__c != null && !visitBookedThisRound(qc);
        qc.Site_Visit_Date_Time__c = siteVisitDateTime;
        saveRequest(qc);

        // The visit itself, under the booking: it shows in the booking's Visits list and in the
        // customer's own visit list (portal and app). Part of the same save - if the visit cannot
        // be created, nothing is booked and the person is told, rather than a date with no visit.
        // Once per External QC round: the first inspection, and each re-inspection after an
        // External rectification for which the CS member chooses to book one.
        if (newRound) {
            new Elevated().create(new List<SObject>{ externalQcVisit(qc, siteVisitDateTime) });
        }

        // Every booking is announced - the inspection engineer, the CS member and the customer
        // are told each time, re-inspections included.
        try {
            notifySiteVisit(qc);
        } catch (Exception notifyFailed) {
            System.debug(LoggingLevel.ERROR,
                'Site visit saved but notifications failed: ' + notifyFailed.getMessage());
        }
    }

    /**
     * The Visit for an external QC site visit. A plain Site Visit with no lead and no channel
     * partner, so none of the partner visit rules, approvals or reminders apply to it.
     * Date and time are split in the booker's own time zone - what they picked on the screen.
     */
    @TestVisible
    private static Visit__c externalQcVisit(QC_Request__c qc, Datetime visitAt) {
        String unit = qc.Unit__r?.Name;
        Id project = qc.Opportunity__r?.Project__c != null
            ? qc.Opportunity__r.Project__c
            : qc.Unit__r?.Floor__r?.Block__r?.Project__c;
        return new Visit__c(
            Opportunity__c = qc.Opportunity__c,
            Account__c = qc.Opportunity__r?.AccountId,
            Contact__c = qc.Opportunity__r?.ContactId,
            Unit__c = qc.Unit__c,
            Project__c = project,
            Visit_Type__c = 'Site Visit',
            Status__c = 'Upcoming',
            Visit_Date__c = visitAt.date(),
            Visit_Time__c = visitAt.time(),
            Purpose_Of_Visit__c = 'Other',
            Other_Purpose_of_Visit__c = EXTERNAL_VISIT_PURPOSE,
            Visit_Description__c = 'External QC site visit for ' + qc.Name
                + (unit == null ? '' : ' (' + unit + ')') + '.'
        );
    }

    /** One person to tell about a site visit: where to write, and the name to greet them by. */
    @TestVisible
    private class SiteVisitRecipient {
        @TestVisible String address;
        @TestVisible String name;
        SiteVisitRecipient(String address, String name) {
            this.address = address;
            this.name = name;
        }
    }

    private static void notifySiteVisit(QC_Request__c qc) {
        List<SiteVisitRecipient> people = siteVisitRecipients(qc);
        if (people.isEmpty()) {
            return;
        }
        sendSiteVisitNotices(qc, people);
    }

    /**
     * Who has to know - one email per PERSON, not per address. Keyed by address, the CS member's
     * entry replaced the inspection engineer's whenever both users shared a mailbox (as they do in
     * the sandboxes), so the engineer was never told about the booking.
     */
    @TestVisible
    private static List<SiteVisitRecipient> siteVisitRecipients(QC_Request__c qc) {
        List<SiteVisitRecipient> people = new List<SiteVisitRecipient>();
        Id engineerId = qc.Inspection_Engineer__c;
        if (qc.Inspection_Engineer__r != null && String.isNotBlank(qc.Inspection_Engineer__r.Email)) {
            people.add(new SiteVisitRecipient(qc.Inspection_Engineer__r.Email, qc.Inspection_Engineer__r.Name));
        }
        Id csMemberId = qc.CS_Member__c != null ? qc.CS_Member__c
            : (qc.Opportunity__r != null ? qc.Opportunity__r.CS_Member__c : null);
        User csMember = qc.CS_Member__r != null ? qc.CS_Member__r
            : (qc.Opportunity__r != null ? qc.Opportunity__r.CS_Member__r : null);
        // The same user in both roles is told once.
        if (csMember != null && String.isNotBlank(csMember.Email) && csMemberId != engineerId) {
            people.add(new SiteVisitRecipient(csMember.Email, csMember.Name));
        }
        if (qc.Opportunity__r != null && qc.Opportunity__r.Account != null
                && String.isNotBlank(qc.Opportunity__r.Account.Email__c)) {
            people.add(new SiteVisitRecipient(qc.Opportunity__r.Account.Email__c, qc.Opportunity__r.Account.Name));
        }
        return people;
    }

    private static void sendSiteVisitNotices(QC_Request__c qc, List<SiteVisitRecipient> people) {

        String unit = qc.Unit__r == null ? '' : qc.Unit__r.Name
            + (String.isBlank(qc.Unit__r.Unit_Name_Code__c) ? '' : ' (' + qc.Unit__r.Unit_Name_Code__c + ')');
        String project = qc.Unit__r != null && qc.Unit__r.Floor__r != null
            && qc.Unit__r.Floor__r.Block__r != null && qc.Unit__r.Floor__r.Block__r.Project__r != null
                ? qc.Unit__r.Floor__r.Block__r.Project__r.Name : '';
        String whenBooked = qc.Site_Visit_Date_Time__c.format('d MMMM yyyy, h:mm a');

        List<EmailTemplate> templates = [
            SELECT Id, Subject, HtmlValue, Body FROM EmailTemplate
            WHERE DeveloperName = 'QC_Site_Visit_Booked' LIMIT 1
        ];

        List<Messaging.SingleEmailMessage> emails = new List<Messaging.SingleEmailMessage>();
        for (SiteVisitRecipient person : people) {
            String address = person.address;
            Map<String, String> values = new Map<String, String>{
                '[[Recipient]]'  => person.name,
                '[[QC Request]]' => qc.Name,
                '[[Unit]]'       => unit,
                '[[Project]]'    => project,
                '[[Visit]]'      => whenBooked
            };
            Messaging.SingleEmailMessage email = new Messaging.SingleEmailMessage();
            email.setToAddresses(new List<String>{ address });
            email.setSaveAsActivity(false);
            if (!templates.isEmpty()) {
                email.setSubject(PartnerEmailSender.fill(templates[0].Subject, values));
                // QC_Site_Visit_Booked is a text-only template: an empty HTML part would make
                // some mail clients show a blank email, so HTML is only sent when there is some.
                if (String.isNotBlank(templates[0].HtmlValue)) {
                    email.setHtmlBody(PartnerEmailSender.fillHtml(templates[0].HtmlValue, values));
                }
                if (String.isNotBlank(templates[0].Body)) {
                    email.setPlainTextBody(PartnerEmailSender.fill(templates[0].Body, values));
                }
            } else {
                email.setSubject('Site visit booked for ' + unit + ' - ' + whenBooked);
                email.setPlainTextBody('Dear ' + person.name + ',\n\n'
                    + 'The external QC site visit for ' + unit + ' at ' + project
                    + ' is booked for ' + whenBooked + '.\n\nQC Request: ' + qc.Name);
            }
            emails.add(email);
        }
        PartnerEmailSender.send(emails);

        // the bell, for the two staff members who have a Salesforce login
        Set<Id> staff = new Set<Id>();
        if (qc.Inspection_Engineer__c != null) { staff.add(qc.Inspection_Engineer__c); }
        if (qc.CS_Member__c != null) { staff.add(qc.CS_Member__c); }
        else if (qc.Opportunity__r != null && qc.Opportunity__r.CS_Member__c != null) {
            staff.add(qc.Opportunity__r.CS_Member__c);
        }
        if (staff.isEmpty()) {
            return;
        }
        List<CustomNotificationType> types = [
            SELECT Id FROM CustomNotificationType WHERE DeveloperName = 'QC_Site_Visit' LIMIT 1
        ];
        if (types.isEmpty()) {
            return;
        }
        Messaging.CustomNotification bell = new Messaging.CustomNotification();
        bell.setNotificationTypeId(types[0].Id);
        bell.setTargetId(qc.Id);
        bell.setTitle('Site visit booked - ' + unit);
        bell.setBody(whenBooked + ' for ' + qc.Name);
        // CustomNotification takes the ids as text, not as a Set<Id>
        Set<String> recipients = new Set<String>();
        for (Id staffId : staff) {
            recipients.add(String.valueOf(staffId));
        }
        bell.send(recipients);
    }

    /** Extension the checklist upload accepts. */
    private static final String PDF_EXTENSION = 'pdf';

    /**
     * What may be attached to a checklist. QA asked for photographs as well as the PDF report:
     * an inspector on site has a camera, not a scanner.
     */
    private static final Set<String> ALLOWED_UPLOAD_EXTENSIONS = new Set<String>{
        'pdf', 'png', 'jpg', 'jpeg', 'heic', 'webp'
    };

    /** The two stages a checklist attachment can belong to. */
    private static final String STAGE_INTERNAL = 'Internal';
    private static final String STAGE_EXTERNAL = 'External';

    /** Which stage a request is collecting files for right now. */
    private static String stageOf(String status) {
        return isExternalStage(status) ? STAGE_EXTERNAL : STAGE_INTERNAL;
    }

    /** How long the public links in a rectification email stay open. */
    private static final Integer FILE_LINK_DAYS = 30;

    /**
     * The stage tag of the saved unticked-points PDF. Not Internal or External, so the PDF is never
     * listed, locked or linked as one of the checklist's own uploads.
     */
    private static final String STAGE_RECTIFICATION_PDF = 'Rectification PDF';

    /**
     * The latest versions of the files uploaded on this request's checklist for one stage, newest
     * first - the same files the checklist screen lists for that stage. Files from before the
     * stage tag existed count as Internal, as they do on the screen.
     */
    @TestVisible
    private static List<ContentVersion> checklistFileVersions(Id qcRequestId, String stage) {
        List<ContentVersion> files = new List<ContentVersion>();
        Set<Id> documentIds = new Set<Id>();
        for (ContentDocumentLink link : [
            SELECT ContentDocumentId FROM ContentDocumentLink
            WHERE LinkedEntityId = :qcRequestId WITH SYSTEM_MODE
        ]) {
            documentIds.add(link.ContentDocumentId);
        }
        if (documentIds.isEmpty()) {
            return files;
        }
        for (ContentVersion version : [
            SELECT Id, Title, FileExtension, ContentSize, QC_Stage__c, ContentDocumentId FROM ContentVersion
            WHERE ContentDocumentId IN :documentIds AND IsLatest = true
            WITH SYSTEM_MODE
            ORDER BY CreatedDate DESC
        ]) {
            String fileStage = version.QC_Stage__c == null ? STAGE_INTERNAL : version.QC_Stage__c;
            if (fileStage != stage) {
                continue;
            }
            if (String.isBlank(version.FileExtension)
                    || !ALLOWED_UPLOAD_EXTENSIONS.contains(version.FileExtension.toLowerCase())) {
                continue;
            }
            files.add(version);
        }
        return files;
    }

    /**
     * Keep the unticked-points PDF as a file on the QC Request, so it can be shared by link like
     * the checklist uploads - and so the request keeps a copy of what each contractor was sent.
     */
    @TestVisible
    private static ContentVersion savePointsPdf(Id qcRequestId, QcRectificationPdf.Result pdf) {
        // Each email's PDF is a separate file on the request, so number them - "... - v1",
        // "... - v2" - rather than leave several files with the same name. The versioned name is
        // also used if the PDF ends up attached to the email instead of linked.
        String baseTitle = pdf.fileName.removeEndIgnoreCase('.pdf');
        String title = baseTitle + ' - v' + nextPointsPdfVersion(qcRequestId, baseTitle);
        pdf.fileName = title + '.pdf';
        ContentVersion version = new ContentVersion(
            Title = title,
            PathOnClient = pdf.fileName,
            VersionData = pdf.body,
            FirstPublishLocationId = qcRequestId,
            QC_Stage__c = STAGE_RECTIFICATION_PDF
        );
        Database.insert(version, AccessLevel.SYSTEM_MODE);
        return [
            SELECT Id, Title, FileExtension FROM ContentVersion WHERE Id = :version.Id WITH SYSTEM_MODE
        ];
    }

    /**
     * The next version number for a points PDF with this base title on this request: one more
     * than the highest already there. A PDF saved before versioning (the bare base title) counts
     * as v1. Taking the highest rather than counting keeps numbers unique if one is deleted.
     */
    @TestVisible
    private static Integer nextPointsPdfVersion(Id qcRequestId, String baseTitle) {
        Set<Id> documentIds = new Set<Id>();
        for (ContentDocumentLink link : [
            SELECT ContentDocumentId FROM ContentDocumentLink
            WHERE LinkedEntityId = :qcRequestId WITH SYSTEM_MODE
        ]) {
            documentIds.add(link.ContentDocumentId);
        }
        if (documentIds.isEmpty()) {
            return 1;
        }
        String versionPrefix = baseTitle + ' - v';
        Integer highest = 0;
        for (ContentVersion existing : [
            SELECT Title FROM ContentVersion
            WHERE ContentDocumentId IN :documentIds AND IsLatest = true
                AND QC_Stage__c = :STAGE_RECTIFICATION_PDF
            WITH SYSTEM_MODE
        ]) {
            String existingTitle = existing.Title == null ? '' : existing.Title;
            if (existingTitle.equalsIgnoreCase(baseTitle)) {
                highest = Math.max(highest, 1);
            } else if (existingTitle.startsWithIgnoreCase(versionPrefix)) {
                String suffix = existingTitle.substring(versionPrefix.length());
                if (suffix.isNumeric() && suffix.length() <= 6) {
                    highest = Math.max(highest, Integer.valueOf(suffix));
                }
            }
        }
        return highest + 1;
    }

    /**
     * Public, view-only links to these files, by ContentVersion id, each expiring after
     * FILE_LINK_DAYS. Empty if the links cannot be made (public links switched off in the org,
     * say) - the email then names the files instead.
     */
    @TestVisible
    private static Map<Id, String> publicLinks(List<ContentVersion> files) {
        Map<Id, String> urlByVersion = new Map<Id, String>();
        if (files == null || files.isEmpty()) {
            return urlByVersion;
        }
        try {
            List<ContentDistribution> links = new List<ContentDistribution>();
            for (ContentVersion file : files) {
                links.add(new ContentDistribution(
                    Name = file.Title.left(100),
                    ContentVersionId = file.Id,
                    PreferencesAllowViewInBrowser = true,
                    PreferencesAllowOriginalDownload = true,
                    PreferencesLinkLatestVersion = true,
                    PreferencesNotifyOnVisit = false,
                    PreferencesPasswordRequired = false,
                    PreferencesExpires = true,
                    ExpiryDate = System.now().addDays(FILE_LINK_DAYS)
                ));
            }
            Database.insert(links, AccessLevel.SYSTEM_MODE);
            Set<Id> linkIds = new Map<Id, ContentDistribution>(links).keySet();
            for (ContentDistribution link : [
                SELECT ContentVersionId, DistributionPublicUrl FROM ContentDistribution
                WHERE Id IN :linkIds WITH SYSTEM_MODE
            ]) {
                urlByVersion.put(link.ContentVersionId, link.DistributionPublicUrl);
            }
        } catch (Exception linksFailed) {
            System.debug(LoggingLevel.ERROR,
                'Public links to the rectification files could not be made: ' + linksFailed.getMessage());
        }
        return urlByVersion;
    }

    /**
     * The "Rectification documents" block for the {{FILE_LINKS}} place in the template: the
     * unticked-points PDF first, then the inspection files, each as its public link - or by name
     * only, when its link could not be made.
     */
    @TestVisible
    private static String fileLinksHtml(
        ContentVersion pdfFile, List<ContentVersion> files, Map<Id, String> urlByVersion
    ) {
        List<ContentVersion> all = new List<ContentVersion>();
        if (pdfFile != null) {
            all.add(pdfFile);
        }
        if (files != null) {
            all.addAll(files);
        }
        if (all.isEmpty()) {
            return '';
        }
        Boolean anyUnlinked = false;
        String items = '';
        for (ContentVersion file : all) {
            String name = (file.Title + (String.isBlank(file.FileExtension) ? '' : '.' + file.FileExtension))
                .escapeHtml4();
            if (pdfFile != null && file.Id == pdfFile.Id) {
                name = 'Unticked checklist points (PDF) - ' + name;
            }
            String url = urlByVersion == null ? null : urlByVersion.get(file.Id);
            if (url == null) {
                anyUnlinked = true;
            }
            items += '<li style="margin:4px 0;">'
                + (url == null ? name
                    : '<a href="' + url.escapeHtml4() + '" style="color:#101f3d;">' + name + '</a>')
                + '</li>';
        }
        String intro = 'Open the documents for this rectification here (the links expire in '
            + FILE_LINK_DAYS + ' days).'
            + (anyUnlinked ? ' Any without a link can be had from the QC Manager.' : '');
        return '<div style="margin-top:22px;padding:14px 18px;border:1px solid #e1e5eb;'
            + 'border-radius:6px;background-color:#f7f9fc;font-size:13px;line-height:1.6;color:#333333;">'
            + '<p style="margin:0 0 6px 0;"><strong>Rectification documents</strong></p>'
            + '<p style="margin:0 0 6px 0;color:#52606d;">' + intro + '</p>'
            + '<ul style="margin:0;padding-left:18px;">' + items + '</ul></div>';
    }

    /** A checklist PDF already attached to the QC Request. */
    public class ChecklistFile {
        @AuraEnabled public Id contentDocumentId;
        @AuraEnabled public String name;
        @AuraEnabled public String uploadedBy;
        @AuraEnabled public Datetime uploadedOn;
        /** Submitted with the checklist, so it can no longer be removed. */
        @AuraEnabled public Boolean locked;
    }

    /**
     * Lock every file attached on this request's checklist for one stage - called when that
     * checklist is submitted. Files from before the stage tag existed count as Internal.
     */
    @TestVisible
    private static void lockChecklistFiles(Id qcRequestId, String stage) {
        Set<Id> documentIds = new Set<Id>();
        for (ContentDocumentLink link : [
            SELECT ContentDocumentId FROM ContentDocumentLink
            WHERE LinkedEntityId = :qcRequestId WITH SYSTEM_MODE
        ]) {
            documentIds.add(link.ContentDocumentId);
        }
        if (documentIds.isEmpty()) {
            return;
        }
        List<ContentVersion> toLock = new List<ContentVersion>();
        for (ContentVersion version : [
            SELECT Id, QC_Stage__c FROM ContentVersion
            WHERE ContentDocumentId IN :documentIds AND IsLatest = true AND QC_File_Locked__c = false
            WITH SYSTEM_MODE
        ]) {
            String fileStage = version.QC_Stage__c == null ? STAGE_INTERNAL : version.QC_Stage__c;
            if (fileStage == stage) {
                toLock.add(new ContentVersion(Id = version.Id, QC_File_Locked__c = true));
            }
        }
        if (!toLock.isEmpty()) {
            Database.update(toLock, false, AccessLevel.SYSTEM_MODE);
        }
    }

    /**
     * The checklist PDFs already sitting under this QC Request.
     *
     * Runs as the user on purpose. The engineer reaches the QC Request through its own share, and
     * files linked to a record come back with it, so nothing here needs elevating.
     */
    @AuraEnabled(cacheable=true)
    public static List<ChecklistFile> getChecklistFiles(Id qcRequestId) {
        List<ChecklistFile> files = new List<ChecklistFile>();
        if (qcRequestId == null) {
            return files;
        }
        List<QC_Request__c> requests = [
            SELECT QC_Request_Status__c FROM QC_Request__c WHERE Id = :qcRequestId
            WITH SYSTEM_MODE LIMIT 1
        ];
        String wantedStage = requests.isEmpty()
            ? STAGE_INTERNAL
            : stageOf(requests[0].QC_Request_Status__c);

        // ContentDocumentLink cannot be used in a semi-join, so the ids are collected first.
        Set<Id> documentIds = new Set<Id>();
        for (ContentDocumentLink link : [
            SELECT ContentDocumentId FROM ContentDocumentLink
            WHERE LinkedEntityId = :qcRequestId WITH SYSTEM_MODE
        ]) {
            documentIds.add(link.ContentDocumentId);
        }
        Map<Id, String> stageByDocument = new Map<Id, String>();
        Set<Id> lockedDocuments = new Set<Id>();
        if (!documentIds.isEmpty()) {
            for (ContentVersion version : [
                SELECT ContentDocumentId, QC_Stage__c, QC_File_Locked__c FROM ContentVersion
                WHERE ContentDocumentId IN :documentIds AND IsLatest = true WITH SYSTEM_MODE
            ]) {
                stageByDocument.put(version.ContentDocumentId, version.QC_Stage__c);
                if (version.QC_File_Locked__c == true) {
                    lockedDocuments.add(version.ContentDocumentId);
                }
            }
        }

        for (ContentDocumentLink link : [
            SELECT ContentDocumentId,
                   ContentDocument.Title,
                   ContentDocument.FileExtension,
                   ContentDocument.CreatedDate,
                   ContentDocument.CreatedBy.Name
            FROM ContentDocumentLink
            WHERE LinkedEntityId = :qcRequestId
            ORDER BY ContentDocument.CreatedDate DESC
        ]) {
            String extension = link.ContentDocument.FileExtension;
            if (String.isBlank(extension)
                    || !ALLOWED_UPLOAD_EXTENSIONS.contains(extension.toLowerCase())) {
                continue;
            }
            // A photo taken during the internal inspection is evidence for THAT inspection. It is
            // not shown on the external form, which is what QA reported. Files uploaded before this
            // field existed carry no stage and stay visible on the internal form, where they were
            // put.
            String fileStage = stageByDocument.get(link.ContentDocumentId);
            if (fileStage == null) { fileStage = STAGE_INTERNAL; }
            if (fileStage != wantedStage) {
                continue;
            }
            ChecklistFile file = new ChecklistFile();
            file.contentDocumentId = link.ContentDocumentId;
            file.name = link.ContentDocument.Title;
            file.uploadedBy = link.ContentDocument.CreatedBy.Name;
            file.uploadedOn = link.ContentDocument.CreatedDate;
            file.locked = lockedDocuments.contains(link.ContentDocumentId);
            files.add(file);
        }
        return files;
    }

    /**
     * Remove anything just uploaded that is not an allowed type, tag the rest with their stage,
     * and report what was removed.
     *
     * The accept list on lightning-file-upload only filters the file picker - a user can still
     * switch it to "All Files". This is the server half of the rule, and the rule is now PDFs AND
     * photographs, because an inspector on site has a camera rather than a scanner.
     *
     * It checks the extension Salesforce recorded, not the bytes inside the file, so a document
     * renamed to .pdf would still get through. That is the same limit the picker has, and reading
     * every upload into heap to look at its header would cost more than the problem is worth.
     */
    @AuraEnabled
    public static List<String> screenChecklistUploads(Id qcRequestId, List<Id> contentDocumentIds) {
        List<String> rejected = new List<String>();
        if (contentDocumentIds == null || contentDocumentIds.isEmpty()) {
            return rejected;
        }
        List<ContentDocument> toDelete = new List<ContentDocument>();
        Set<Id> kept = new Set<Id>();
        for (ContentDocument doc : [
            SELECT Id, Title, FileExtension FROM ContentDocument WHERE Id IN :contentDocumentIds
        ]) {
            Boolean allowed = String.isNotBlank(doc.FileExtension)
                && ALLOWED_UPLOAD_EXTENSIONS.contains(doc.FileExtension.toLowerCase());
            if (allowed) {
                kept.add(doc.Id);
            } else {
                rejected.add(doc.Title);
                toDelete.add(doc);
            }
        }
        if (!toDelete.isEmpty()) {
            // Partial success: a file we cannot delete is still worth telling the user about.
            Database.delete(toDelete, false);
        }

        // Stamp what was kept with the stage it belongs to, so the other stage's form never shows
        // it. Done here rather than on the upload itself because only the server knows the stage.
        if (!kept.isEmpty() && qcRequestId != null) {
            List<QC_Request__c> requests = [
                SELECT QC_Request_Status__c FROM QC_Request__c WHERE Id = :qcRequestId
                WITH SYSTEM_MODE LIMIT 1
            ];
            String stage = requests.isEmpty()
                ? STAGE_INTERNAL
                : stageOf(requests[0].QC_Request_Status__c);
            List<ContentVersion> toStamp = new List<ContentVersion>();
            for (ContentVersion version : [
                SELECT Id, QC_Stage__c FROM ContentVersion
                WHERE ContentDocumentId IN :kept AND IsLatest = true WITH SYSTEM_MODE
            ]) {
                version.QC_Stage__c = stage;
                toStamp.add(version);
            }
            if (!toStamp.isEmpty()) {
                Database.update(toStamp, false, AccessLevel.SYSTEM_MODE);
            }
        }
        return rejected;
    }

    /**
     * Remove an attachment the inspector has just put on, before the checklist is saved.
     *
     * Deleting the ContentDocument takes its links with it. Only a file actually attached to THIS
     * request can be removed, so a document id from anywhere else is refused rather than deleted.
     */
    @AuraEnabled
    public static void deleteChecklistFile(Id qcRequestId, Id contentDocumentId) {
        if (qcRequestId == null || contentDocumentId == null) {
            throw new AuraHandledException('The file to remove was not named.');
        }
        List<ContentDocumentLink> links = [
            SELECT ContentDocumentId FROM ContentDocumentLink
            WHERE LinkedEntityId = :qcRequestId AND ContentDocumentId = :contentDocumentId
            WITH SYSTEM_MODE LIMIT 1
        ];
        if (links.isEmpty()) {
            throw new AuraHandledException(
                'That file is not attached to this QC Request, so it was not removed.'
            );
        }
        // Submitted with the checklist: settled, like a submitted checklist line.
        Integer locked = [
            SELECT COUNT() FROM ContentVersion
            WHERE ContentDocumentId = :contentDocumentId AND IsLatest = true
            AND QC_File_Locked__c = true
            WITH SYSTEM_MODE
        ];
        if (locked > 0) {
            throw new AuraHandledException(
                'This file was submitted with the checklist, so it can no longer be removed.'
            );
        }
        try {
            Database.delete(new List<Id>{ contentDocumentId }, true, AccessLevel.SYSTEM_MODE);
        } catch (Exception e) {
            throw new AuraHandledException('The file could not be removed: ' + e.getMessage());
        }
    }

    /**
     * Save the request with the status guard told that this change is the checklist's own.
     *
     * QC_Request_Status__c cannot be set by hand (QCRequestTriggerHandler). Everything this screen
     * does to the status is legitimate, so every save from here raises the flag and lowers it again
     * whatever happens.
     */
    private static void saveRequest(QC_Request__c qc) {
        QCRequestTriggerHandler.statusSetByAutomation = true;
        try {
            update qc;
        } finally {
            QCRequestTriggerHandler.statusSetByAutomation = false;
        }
    }

    /** Who owns the External QC step when the booking names no CS member - never the engineer. */
    private static Id qcManagerOrOwner(QC_Request__c qc) {
        List<User> managers = [
            SELECT Id FROM User
            WHERE UserRole.Name = 'Senior Manager QA' AND IsActive = true
            WITH SYSTEM_MODE ORDER BY CreatedDate ASC LIMIT 1
        ];
        return managers.isEmpty() ? qc.OwnerId : managers[0].Id;
    }
}