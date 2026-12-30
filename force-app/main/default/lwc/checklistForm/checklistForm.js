import { LightningElement, api, wire } from 'lwc';

import getInspectionData from '@salesforce/apex/ChecklistFormController.getInspectionData';
import saveResponses from '@salesforce/apex/ChecklistFormController.saveResponses';
import getDlpDatePreview from '@salesforce/apex/ChecklistFormController.getDlpDatePreview';
import completeInternalQc from '@salesforce/apex/ChecklistFormController.completeInternalQc';
import getSiteVisit from '@salesforce/apex/ChecklistFormController.getSiteVisit';
import saveSiteVisit from '@salesforce/apex/ChecklistFormController.saveSiteVisit';
import closeTask from '@salesforce/apex/ChecklistFormController.closeTask';
import getChecklistFiles from '@salesforce/apex/ChecklistFormController.getChecklistFiles';
import screenChecklistUploads from '@salesforce/apex/ChecklistFormController.screenChecklistUploads';
import deleteChecklistFile from '@salesforce/apex/ChecklistFormController.deleteChecklistFile';
import { ShowToastEvent } from 'lightning/platformShowToastEvent';
import { NavigationMixin } from 'lightning/navigation';
import LOGO_WHITE from '@salesforce/resourceUrl/JKP_Logo_White_Sm';
import { refreshApex } from '@salesforce/apex';

export default class ChecklistForm extends NavigationMixin(LightningElement) {

    @api recordId;
    @api taskId;
    qcStage = 'Internal';
    resolvedQcStage;
    wiredInspectionResult;

    inspection;
    rows = [];

    isLoading = true;
    isSaving = false;

    errorMessage;

    showConfirmationPopup = false;
    checkedPointerCount = 0;
    uncheckedPointerCount = 0;
    totalPointerCount = 0;
    pendingInputs = [];
    checkedItems = [];
    uncheckedItems = [];

    // The external inspection cannot start until the site visit is booked and everyone is told.
    siteVisitRequired = false;
    siteVisitBooked = false;
    // A re-inspection after External rectification: the booking is offered again, but the CS
    // member may skip it and go straight on with the checklist.
    siteVisitRebookOffered = false;
    siteVisitSkipped = false;
    wiredSiteVisitResult;
    siteVisitDateTime;
    siteVisitError;
    logoUrl = LOGO_WHITE;

    get showSiteVisitPopup() {
        if (!this.siteVisitRequired) {
            return false;
        }
        if (!this.siteVisitBooked) {
            return true;
        }
        return this.siteVisitRebookOffered && !this.siteVisitSkipped;
    }

    /** The first External QC visit must be booked; a re-inspection's may be skipped. */
    get siteVisitOptional() {
        return this.siteVisitBooked && this.siteVisitRebookOffered;
    }

    get siteVisitCancelLabel() {
        return this.siteVisitOptional ? 'Skip' : 'Cancel';
    }

    // The sheet scrolls its own content, which cut the date picker off at the fold: the calendar
    // opens BELOW the input and an `overflow: auto` ancestor clips it. The DLP popup is two date
    // fields and a line of text, so while it is up the sheet does not need to clip anything.
    get sheetContainerClass() {
        return this.showDlpPopup ? 'sheet-container sheet-container_dlp' : 'sheet-container';
    }

    // DLP popup properties
    showDlpPopup = false;
    isDlpEditing = false;

    dlpStartDate;
    dlpEndDate;
    dlpWindowDays;
    dlpUnitName;

    @wire(getSiteVisit, { qcRequestId: '$recordId' })
    wiredSiteVisit(result) {
        this.wiredSiteVisitResult = result;
        const { data } = result;
        if (data) {
            this.siteVisitRequired = data.isExternal === true;
            this.siteVisitBooked = data.alreadyBooked === true;
            this.siteVisitRebookOffered = data.rebookOffered === true;
        }
    }

    @wire(getInspectionData, {
        qcRequestId: '$recordId',
        qcStage: '$qcStage'
    })
    wiredInspection( result ) {
          this.wiredInspectionResult = result;
          const { data, error } = result;

        if (data) {
           console.log('QC Request ID:', this.recordId);
            console.log('Apex returned stage:', data.qcStage);

            this.inspection = data;
            this.resolvedQcStage = data.qcStage || this.qcStage;

            console.log('Resolved stage:', this.activeQcStage);
            console.log('External QC:', this.isExternalQC);

            this.rows = (data.rows || []).map((row) => ({
                ...row,
                handedOverQuantity: row.handedOverQuantity ?? null,
                remarks: row.remarks || '',
                completed: row.completed === true,
                answered: row.answered === true,
                internalQcCompleted: row.internalQcCompleted === true,
                // Ticked on an earlier submitted inspection, so this line is settled and locked.
               // readOnly: row.readOnly === true
            }));

            this.errorMessage = undefined;
            this.isLoading = false;

        } else if (error) {
            this.inspection = undefined;
            this.rows = [];
            this.errorMessage =
                error.body?.message ||
                'Unable to load the inspection checklist.';
            this.isLoading = false;
        }
    }

    // ---------------------------------------------------------------- checklist attachments
    // Optional on both stages. record-id on the upload links the file straight to the QC
    // Request, so it lands in Notes & Attachments without any extra wiring.
    // Photographs as well as the PDF: an inspector on site has a camera, not a scanner.
    acceptedChecklistFormats = ['.pdf', '.png', '.jpg', '.jpeg', '.heic', '.webp'];
    deletingDocumentId;
    checklistFiles = [];
    checklistUploadError;
    wiredChecklistFilesResult;

    @wire(getChecklistFiles, { qcRequestId: '$recordId' })
    wiredChecklistFiles(result) {
        this.wiredChecklistFilesResult = result;
        if (result.data) {
            this.checklistFiles = result.data;
        }
    }

    get hasChecklistFiles() {
        return this.checklistFiles && this.checklistFiles.length > 0;
    }

    // Each row carries its own "removing" state so one spinner cannot block the others
    get checklistFileRows() {
        return (this.checklistFiles || []).map((file) => ({
            ...file,
            isDeleting: file.contentDocumentId === this.deletingDocumentId,
            // Like a submitted checklist line: removable after Save as Draft, not after Submit.
            canRemove: file.locked !== true
        }));
    }

    get checklistUploadLabel() {
        return `${this.qcStageLabel} checklist PDF or photos`;
    }

    async handleChecklistUpload(event) {
        const uploaded = event.detail.files || [];
        this.checklistUploadError = undefined;
        try {
            const rejected = await screenChecklistUploads({
                qcRequestId: this.recordId,
                contentDocumentIds: uploaded.map((file) => file.documentId)
            });
            // Several files can be picked at once, so the messages count them.
            if (rejected && rejected.length) {
                this.checklistUploadError =
                    'Only PDFs and photos (PNG, JPG, HEIC, WEBP) can be attached, '
                    + (rejected.length === 1 ? 'so this was removed: ' : 'so these were removed: ')
                    + rejected.join(', ');
            } else {
                this.dispatchEvent(
                    new ShowToastEvent({
                        title: 'Attached',
                        message: uploaded.length > 1
                            ? `${uploaded.length} files saved to this QC Request.`
                            : 'Saved to this QC Request.',
                        variant: 'success'
                    })
                );
            }
            await refreshApex(this.wiredChecklistFilesResult);
        } catch (error) {
            this.checklistUploadError =
                error.body?.message || 'The file was uploaded but could not be checked.';
        }
    }

    // Remove an attachment before the checklist is saved - QA asked for a way back from a
    // wrong file, which there was none of.
    async handleChecklistFileDelete(event) {
        const documentId = event.currentTarget.dataset.id;
        const name = event.currentTarget.dataset.name;
        if (!documentId || this.deletingDocumentId) {
            return;
        }
        this.checklistUploadError = undefined;
        this.deletingDocumentId = documentId;
        try {
            await deleteChecklistFile({
                qcRequestId: this.recordId,
                contentDocumentId: documentId
            });
            await refreshApex(this.wiredChecklistFilesResult);
            this.dispatchEvent(
                new ShowToastEvent({
                    title: 'Removed',
                    message: `${name || 'The file'} is no longer attached.`,
                    variant: 'success'
                })
            );
        } catch (error) {
            this.checklistUploadError =
                error.body?.message || 'The file could not be removed.';
        } finally {
            this.deletingDocumentId = undefined;
        }
    }

    get activeQcStage() {
        return this.resolvedQcStage || this.qcStage || 'Internal';
    }

    get isExternalQC() {
        return this.activeQcStage === 'External';
    }

    get qcStageLabel() {
        return this.isExternalQC ? 'External QC' : 'Internal QC';
    }

    get qcCompletedColumnLabel() {
        return this.isExternalQC
            ? 'External QC Completed'
            : 'Internal QC Completed';
    }

    get displayRows() {
        const result = [];
        const rowsById = new Map(
            this.rows.map((row) => [row.questionnaireId, row])
        );

        let currentSection = '';
        let previousQuestionType;
        let previousCategory;

        this.rows.forEach((row) => {
            const section = (row.section || row.item || '').trim();
            const questionType = (row.questionType || '').trim();
            const category = (row.category || '').trim();
            const question = (row.question || '').trim();
            const rowType = (row.rowType || '').trim().toLowerCase();

            const isHeadingRow = ['section', 'category', 'item'].includes(rowType);

            if (section && section !== currentSection) {
                currentSection = section;
                previousQuestionType = undefined;
                previousCategory = undefined;
            }

            if (isHeadingRow) {
                if (rowType === 'section' && question) {
                    if (!section) {
                        currentSection = question;
                    }

                    previousQuestionType = undefined;
                    previousCategory = undefined;
                    return;
                }

                const headingText = question ||
                    (rowType === 'section'
                        ? section
                        : rowType === 'category'
                            ? questionType
                            : category);

                if (headingText) {
                    result.push({
                        key: `heading-${row.questionnaireId}`,
                        sectionName: currentSection,
                        isCategory: rowType === 'category',
                        isItem: rowType === 'item',
                        label: headingText,
                        rowClass: rowType === 'category'
                            ? 'category-row'
                            : 'item-row'
                    });
                }

                if (rowType === 'category') {
                    previousQuestionType = questionType || headingText;
                }

                if (rowType === 'item') {
                    previousCategory = category || headingText;
                }

                return;
            }

            if (questionType && questionType !== previousQuestionType) {
                result.push({
                    key: `type-${row.questionnaireId}`,
                    sectionName: currentSection,
                    isCategory: true,
                    isItem: false,
                    label: questionType,
                    rowClass: 'category-row'
                });

                previousQuestionType = questionType;
                previousCategory = undefined;
            }

            if (category && category !== previousCategory) {
                result.push({
                    key: `category-${row.questionnaireId}`,
                    sectionName: currentSection,
                    isCategory: false,
                    isItem: true,
                    label: category,
                    rowClass: 'item-row'
                });

                previousCategory = category;
            }

            if (!question) {
                return;
            }

            let hierarchyDepth = 0;
            let parentId = row.parentQuestionId;

            const visitedParents = new Set([row.questionnaireId]);

            while (parentId && !visitedParents.has(parentId)) {
                visitedParents.add(parentId);

                const parent = rowsById.get(parentId);

                if (!parent) {
                    break;
                }

                hierarchyDepth += 1;
                parentId = parent.parentQuestionId;
            }

            result.push({
                ...row,
                key: `question-${row.questionnaireId}`,
                isCategory: false,
                isItem: false,
                sectionName: currentSection,
                hasSection: Boolean(currentSection),
                showEmptySection: !currentSection,
                rowNumber: row.rowNumber || '',
                question,
                questionStyle: `padding-left: ${hierarchyDepth * 14}px`,
                rowClass: hierarchyDepth > 0
                    ? 'sub-question-row'
                    : 'question-row'
            });
        });

        const sectionSizes = new Map();

        result.forEach((row) => {
            if (row.sectionName) {
                sectionSizes.set(
                    row.sectionName,
                    (sectionSizes.get(row.sectionName) || 0) + 1
                );
            }
        });

        const startedSections = new Set();

        result.forEach((row) => {
            if (row.sectionName && !startedSections.has(row.sectionName)) {
                row.sectionStart = true;
                row.sectionLabel = row.sectionName;
                row.sectionRowSpan = sectionSizes.get(row.sectionName);
                startedSections.add(row.sectionName);
            } else {
                row.sectionStart = false;
            }
        });

        result.forEach((row) => {
            row.hasSection = Boolean(row.sectionName);
            row.showEmptySection = !row.hasSection;
        });

        return result;
    }

    get hasNoRows() {
        return !this.isLoading && this.rows.length === 0;
    }

    isResponseQuestion(row) {
        const rowType = (row.rowType || '').trim().toLowerCase();
        const isHeadingRow = ['section', 'category', 'item'].includes(rowType);

        return Boolean((row.question || '').trim()) && !isHeadingRow;
    }

    handleQuantityChange(event) {
        const id = event.target.dataset.id;
        // if (this.isLockedRow(id)) {
        //     return;
        // }
        const value = event.detail.value;

        this.rows = this.rows.map((row) =>
            row.questionnaireId === id
                ? {
                    ...row,
                    handedOverQuantity:
                        value === '' || value === null
                            ? null
                            : Number(value),
                    answered:
                        value === '' || value === null
                            ? row.answered
                            : true
                }
                : row
        );
    }

    handleRemarksChange(event) {
        const id = event.target.dataset.id;
        // if (this.isLockedRow(id)) {
        //     return;
        // }
        const value = event.detail.value;

        this.rows = this.rows.map((row) =>
            row.questionnaireId === id
                ? {
                    ...row,
                    remarks: value,
                    answered: value ? true : row.answered
                }
                : row
        );
    }

    handleInternalQCChange(event) {
        const id = event.target.dataset.id;
        // if (this.isLockedRow(id)) {
        //     return;
        // }
        const value = event.target.checked;

        this.rows = this.rows.map((row) =>
            row.questionnaireId === id
                ? {
                    ...row,
                    completed: this.isExternalQC
                        ? value
                        : row.completed,
                    internalQcCompleted: this.isExternalQC
                        ? row.internalQcCompleted
                        : value
                }
                : row
        );
    }

    get documentTitle() {
        return 'Final Inspection / Handover Inventory List';
    }

    get submitButtonLabel() {
        return `Submit ${this.qcStageLabel} Inspection`;
    }
    get saveInspectionButtonLabel() {
        return 'Save as Draft';
    }

    handleConfirmationCancel() {
        this.showConfirmationPopup = false;
    }

  

    get allInternalQCCompleted() {
        const questionRows = this.rows.filter(
            (row) => this.isResponseQuestion(row)
        );

        return questionRows.length > 0 &&
            questionRows.every(
                (row) => row.internalQcCompleted === true
            );
    }

    /** Is this line settled by an earlier submitted inspection? */
    // isLockedRow(questionnaireId) {
    //     const row = this.rows.find(
    //         (candidate) => candidate.questionnaireId === questionnaireId
    //     );
    //     return row ? row.readOnly === true : false;
    // }

    isTicked(row) {
        return this.isExternalQC
            ? row.completed === true
            : row.internalQcCompleted === true;
    }

    calculatePointerCounts() {
        const questionRows = this.rows.filter(
            (row) => this.isResponseQuestion(row)
        );

        this.totalPointerCount = questionRows.length;

        const ticked = questionRows.filter((row) => this.isTicked(row));
        const notTicked = questionRows.filter((row) => !this.isTicked(row));

        this.checkedPointerCount = ticked.length;
        this.uncheckedPointerCount = notTicked.length;

        // The popup lists the lines themselves, not just how many there are, so the engineer
        // can see what is about to go for rectification.
        const describe = (row) => ({
            key: row.questionnaireId,
            label: [row.rowNumber, row.question].filter(Boolean).join(' '),
            remarks: row.remarks || ''
        });
        this.checkedItems = ticked.map(describe);
        this.uncheckedItems = notTicked.map(describe);
    }

    get hasCheckedItems() {
        return this.checkedItems.length > 0;
    }

    get hasUncheckedItems() {
        return this.uncheckedItems.length > 0;
    }

    /** The question by the buttons, worded for one point or many. */
    get uncheckedSummary() {
        const n = this.uncheckedPointerCount || 0;
        return n === 1
            ? '1 checklist point is still not ticked. Send this inspection for rectification?'
            : `${n} checklist points are still not ticked. Send this inspection for rectification?`;
    }

    /**
     * Width of the green part of the progress bar: the share of points ticked. Rounded down, and
     * held short of full while anything is open - 218 of 219 must not look complete.
     */
    get tickedBarStyle() {
        const total = this.totalPointerCount || 0;
        let pct = total > 0 ? Math.floor((this.checkedPointerCount / total) * 100) : 0;
        if (this.uncheckedPointerCount > 0) {
            pct = Math.min(pct, 97);
        }
        return `width: ${pct}%;`;
    }

    /** What the spinner says, so the wait explains itself. */
    get savingMessage() {
        return this.showConfirmationPopup
            ? 'Submitting the inspection...'
            : 'Saving your responses...';
    }

    async handleSaveInspection() {
        this.isSaving = true;

        try {
            const inputs = this.rows
                .filter((row) => this.isResponseQuestion(row))
                .map((row) => ({
                    questionnaireId: row.questionnaireId,
                    handedOverQuantity: row.handedOverQuantity,
                    remarks: row.remarks,
                    completed: row.completed,
                    answered: row.answered,
                    internalQcCompleted: row.internalQcCompleted
                }));

            if (inputs.length === 0) {
                throw new Error('No checklist questions available to save.');
            }

            await saveResponses({
                qcRequestId: this.recordId,
                inputs: inputs,
                qcStage: this.activeQcStage,
                actionType: 'SAVE'
            });

            this.dispatchEvent(
                new ShowToastEvent({
                    title: 'Success',
                    message: 'Your draft response has been saved successfully.',
                    variant: 'success'
                })
            );

            // A draft leaves the task open and the QC Request status untouched - it is only a
            // place to stop. Closing the task here would end the inspection.
            await this.navigateBack();

        } catch (error) {
            this.dispatchEvent(
                new ShowToastEvent({
                    title: 'Save failed',
                    message: error.body?.message || error.message,
                    variant: 'error'
                })
            );
        } finally {
            this.isSaving = false;
        }
    }
    async handleUnderRectification() {
        this.isSaving = true;

        try {
            await saveResponses({
                qcRequestId: this.recordId,
                inputs: this.pendingInputs,
                qcStage: this.activeQcStage,
                actionType: 'RECTIFICATION'
            });

            this.showConfirmationPopup = false;

            this.dispatchEvent(
                new ShowToastEvent({
                    title: 'Success',
                    message: `${this.qcStageLabel} marked Under Rectification.`,
                    variant: 'success'
                })
            );

            await this.closeTask();
            await this.navigateBack();

        } catch (error) {
            this.dispatchEvent(
                new ShowToastEvent({
                    title: 'Error',
                    message: error.body?.message || error.message,
                    variant: 'error'
                })
            );
        } finally {
            this.isSaving = false;
        }
    }

    // submit button
    
    async handleSubmit() {
        this.isSaving = true;

        try {
            const inputs = this.rows
                .filter((row) => this.isResponseQuestion(row))
                .map((row) => ({
                    questionnaireId: row.questionnaireId,
                    handedOverQuantity: row.handedOverQuantity,
                    remarks: row.remarks,
                    completed: row.completed,
                    answered: row.answered,
                    internalQcCompleted: row.internalQcCompleted
                }));

            if (inputs.length === 0) {
                throw new Error('No checklist questions available to save.');
            }

            this.pendingInputs = inputs;

            // First save the checklist responses
            await saveResponses({
                qcRequestId: this.recordId,
                inputs: this.pendingInputs,
                qcStage: this.activeQcStage,
                actionType: 'SUBMIT'
            });

            // The submit locked this stage's files; the list must stop offering to remove them.
            if (this.wiredChecklistFilesResult) {
                refreshApex(this.wiredChecklistFilesResult);
            }

            this.calculatePointerCounts();

            this.dispatchEvent(
                new ShowToastEvent({
                    title: 'Success',
                    message: `${this.qcStageLabel} responses saved successfully.`,
                    variant: 'success'
                })
            );

            if (this.uncheckedPointerCount === 0) {
                if (this.isExternalQC) {
                    await saveResponses({
                        qcRequestId: this.recordId,
                        inputs: this.pendingInputs,
                        qcStage: this.activeQcStage,
                        actionType: 'PROCEED'
                    });

                    this.dispatchEvent(
                        new ShowToastEvent({
                            title: 'Success',
                            message: 'External QC marked as Completed.',
                            variant: 'success'
                        })
                    );

                    await this.closeTask();
                    await this.navigateBack();
                    return;
                }

                // Every line is ticked: confirm the unit's DLP dates. Internal QC completes with
                // them, and they are saved on the UNIT - its bookings and QC Requests read them
                // from there.
                const dlpData = await getDlpDatePreview({
                    qcRequestId: this.recordId
                });
                this.dlpStartDate = dlpData.dlpStartDate;
                this.dlpEndDate = dlpData.dlpEndDate;
                this.dlpWindowDays = dlpData.dlpWindowDays;
                this.dlpUnitName = dlpData.unitName;

                this.showDlpPopup = true;
                this.isDlpEditing = false;
                return;
            }

            // Unchecked pointers exist: show confirmation popup
            this.showConfirmationPopup = true;

        } catch (error) {
            this.dispatchEvent(
                new ShowToastEvent({
                    title: 'Save failed',
                    message: error.body?.message || error.message,
                    variant: 'error'
                })
            );
        } finally {
            this.isSaving = false;
        }
    }


    handleDlpEdit() {
        this.isDlpEditing = true;
    }

    /**
     * The window the chosen dates actually cover, counted live as the engineer edits them.
     *
     * The line above it reports what the Block is configured for, which never changes - so when
     * someone moved a date and the figure stayed on 5 it looked frozen. These are two different
     * numbers and the screen now shows both.
     */
    get selectedDlpDays() {
        if (!this.dlpStartDate || !this.dlpEndDate) {
            return null;
        }
        const start = Date.parse(`${this.dlpStartDate}T00:00:00Z`);
        const end = Date.parse(`${this.dlpEndDate}T00:00:00Z`);
        if (Number.isNaN(start) || Number.isNaN(end) || end < start) {
            return null;
        }
        return Math.round((end - start) / 86400000);
    }

    get hasSelectedDlpDays() {
        return this.selectedDlpDays !== null;
    }

    /** True when the engineer has moved the dates away from the configured window. */
    get dlpDiffersFromConfigured() {
        return this.hasSelectedDlpDays
            && this.dlpWindowDays !== undefined
            && this.dlpWindowDays !== null
            && Number(this.selectedDlpDays) !== Number(this.dlpWindowDays);
    }

    get dlpSelectedClass() {
        return this.dlpDiffersFromConfigured
            ? 'dlp-selected dlp-selected_changed'
            : 'dlp-selected';
    }

    handleDlpStartDateChange(event) {
        this.dlpStartDate = event.detail.value;
    }

    handleDlpEndDateChange(event) {
        this.dlpEndDate = event.detail.value;
    }

    async handleDlpContinue() {
        this.isSaving = true;

        try {
            await completeInternalQc({
                qcRequestId: this.recordId,
                dlpStartDate: this.dlpStartDate,
                dlpEndDate: this.dlpEndDate
            });

            this.dispatchEvent(
                new ShowToastEvent({
                    title: 'Success',
                    message: `Internal QC marked as Completed. DLP dates saved on ${this.dlpUnitName || 'the unit'}.`,
                    variant: 'success'
                })
            );

            this.showDlpPopup = false;
            await refreshApex(this.wiredInspectionResult);
            await this.closeTask();
            await this.navigateBack();

        } catch (error) {
            this.dispatchEvent(
                new ShowToastEvent({
                    title: 'Error',
                    message: error.body?.message || error.message,
                    variant: 'error'
                })
            );
        } finally {
            this.isSaving = false;
        }
    }

    handleSiteVisitChange(event) {
        this.siteVisitDateTime = event.detail.value;
        this.siteVisitError = undefined;
    }

    /** Book the visit, tell everyone, then let the checklist through. */
    async handleSiteVisitContinue() {
        if (!this.siteVisitDateTime) {
            this.siteVisitError = 'Please choose the site visit date and time.';
            return;
        }
        this.isSaving = true;
        try {
            await saveSiteVisit({
                qcRequestId: this.recordId,
                siteVisitDateTime: this.siteVisitDateTime
            });
            this.dispatchEvent(
                new ShowToastEvent({
                    title: 'Site visit booked',
                    message: 'The customer, CS member and inspection engineer have been notified. '
                        + 'Open this checklist again on the day of the visit to record the inspection.',
                    variant: 'success'
                })
            );
            this.siteVisitBooked = true;
            this.siteVisitRebookOffered = false;
            // getSiteVisit is cacheable: without this, coming back to the form could replay the
            // answer from before the booking and ask for the visit again.
            if (this.wiredSiteVisitResult) {
                try {
                    await refreshApex(this.wiredSiteVisitResult);
                } catch (refreshError) {
                    // The booking is saved; a stale cache only means the popup may show once more.
                }
            }
            // Booking the visit is not the inspection. Letting the form fall open here put the
            // inspector straight into the External QC checklist on a unit nobody had visited yet,
            // which is what QA reported. Coming back when the visit is already booked still opens
            // the checklist - that is the path to actually recording it.
            this.navigateBack();
            return;
        } catch (error) {
            this.siteVisitError =
                error.body?.message || error.message || 'The site visit could not be booked.';
        } finally {
            this.isSaving = false;
        }
    }

    handleSiteVisitCancel() {
        if (this.siteVisitOptional) {
            // Re-inspection: no new visit this time - carry on with the checklist.
            this.siteVisitSkipped = true;
            this.siteVisitError = undefined;
            return;
        }
        this.navigateBack();
    }

    handleCancel() {
        this.navigateBack();
    }

    get dlpEditButtonDisabled() {
        return this.isDlpEditing || this.isSaving;
    }

    get isDlpReadOnly() {
        return !this.isDlpEditing;
    }

    @api
    async navigateBack() {
        this[NavigationMixin.Navigate]({
            type: 'standard__recordPage',
            attributes: {
                recordId: this.recordId,
                objectApiName: 'QC_Request__c',
                actionName: 'view'
            }
        });
    }

    async closeTask() {
        try {
            await closeTask({ taskId: this.taskId });
        } catch (e) {
            console.error('Error closing task:', e);
        }
    }
}