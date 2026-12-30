import { LightningElement, api, track } from 'lwc';
import { ShowToastEvent } from 'lightning/platformShowToastEvent';
import { CloseActionScreenEvent } from 'lightning/actions';
import { notifyRecordUpdateAvailable } from 'lightning/uiRecordApi';
import { RefreshEvent } from 'lightning/refresh';
import LOGO_WHITE from '@salesforce/resourceUrl/Logo_White';
import { uploadFileToFolder } from 'c/sharePointUploader';

import load from '@salesforce/apex/AddendumChangeController.load';
import refreshFolders from '@salesforce/apex/AddendumChangeController.refreshFolders';
import saveDetails from '@salesforce/apex/AddendumChangeController.saveDetails';
import saveAndCloseVerifyTask from '@salesforce/apex/AddendumChangeController.saveAndCloseVerifyTask';
import confirmAddendum from '@salesforce/apex/AddendumChangeController.confirmAddendum';
import recordSigning from '@salesforce/apex/AddendumChangeController.recordSigning';

const VERIFY = 'Verify & Upload Addendum Documents';
const CONFIRM = 'Confirm Addendum Draft';
const SIGNING = 'Sign the Addendum';

const OUTPUT_FOLDERS = {
    [CONFIRM]: 'Confirmed Addendum',
    [SIGNING]: 'Signed Addendum'
};

/**
 * The one Next Action screen of the Addendum lane that covers every change except adding a
 * co-purchaser. All three tasks open it, and it shows the panel for the step the ticket is on -
 * with the fields that THIS sub type needs and no others.
 */
export default class AddendumChangeNextAction extends LightningElement {
    @api recordId;
    logoWhite = LOGO_WHITE;

    @track view;
    @track form = {};
    remarks = '';
    clmDgpId = null;

    isLoading = false;
    isSaving = false;
    uploading = false;
    uploadingName = '';
    uploadPercent = 0;

    connectedCallback() {
        if (this.recordId) {
            this.loadEverything();
        }
    }

    async loadEverything() {
        this.isLoading = true;
        try {
            const view = await load({ recordId: this.recordId });
            this.view = view;
            this.form = {
                changeSummary: view.changeSummary || '',
                amountBefore: view.amountBefore === undefined ? '' : view.amountBefore,
                amountAfter: view.amountAfter === undefined ? '' : view.amountAfter,
                carParkCount: view.carParkCount === undefined ? '' : view.carParkCount,
                applicantToRemove: view.applicantToRemove || '',
                approvedBy: view.approvedBy || '',
                approvedOn: view.approvedOn || '',
                signingDate: view.signingDate || this.today,
                uploadDate: view.uploadDate || this.today
            };
        } catch (error) {
            this.showToast('This screen could not be loaded', this.messageOf(error), 'error');
        } finally {
            this.isLoading = false;
        }
    }

    get today() {
        return new Date().toISOString().slice(0, 10);
    }

    // ------------------------------------------------------------------ which step is showing
    get hasStep() {
        return !!this.view && !!this.view.openStep;
    }
    get isVerifyStep() {
        return this.hasStep && this.view.openStep === VERIFY;
    }
    get isConfirmStep() {
        return this.hasStep && this.view.openStep === CONFIRM;
    }
    get isSigningStep() {
        return this.hasStep && this.view.openStep === SIGNING;
    }
    get nothingToDo() {
        return !!this.view && !this.view.openStep;
    }
    get nothingToDoMessage() {
        if (this.view && this.view.isOtherAddendumLane === false) {
            return 'This screen covers the Addendum changes other than adding a co-purchaser. This '
                + 'ticket is not one of them, so there is nothing for it to do here.';
        }
        return 'There is no open task on this ticket. Either every step is done, or it is waiting '
            + 'on somebody else. Open the ticket to see where it has got to.';
    }

    get pageTitle() {
        if (this.isVerifyStep) return 'Verify the Addendum Change';
        if (this.isConfirmStep) return 'Confirm the Addendum (Legal)';
        if (this.isSigningStep) return 'Sign the Addendum';
        return 'Addendum';
    }

    get completeLabel() {
        if (this.isVerifyStep) return 'Save & Complete Task';
        if (this.isConfirmStep) return 'Confirm & Email the Addendum';
        return 'Complete Signing & Close Ticket';
    }

    get isBusy() {
        return this.isSaving || this.uploading || this.isLoading;
    }

    // ------------------------------------------------------------------ CLM addendum (Legal)
    get caseId() {
        return (this.view && this.view.caseId) || this.recordId;
    }
    handleClmReady(event) {
        this.clmDgpId = event.detail.dgpId;
    }
    handleClmCleared() {
        this.clmDgpId = null;
    }
    markClmUsed() {
        const panel = this.template.querySelector('c-case-clm-document');
        if (panel) {
            panel.markUsed();
        }
    }

    // ------------------------------------------------------------------ context + labels
    get subTypeLabel() {
        return (this.view && this.view.subType) || '--';
    }
    get customerLabel() {
        return (this.view && this.view.customer) || '--';
    }
    get unitLabel() {
        if (!this.view) return '--';
        return this.view.unitName || this.view.bookingName || '--';
    }
    get complianceLabel() {
        return (this.view && this.view.complianceOutcome) || 'Not recorded yet';
    }
    get changeSummaryLabel() {
        return this.form.changeSummary || '--';
    }
    get amountBeforeLabel() {
        return this.form.amountBefore === '' || this.form.amountBefore === null ? '--' : String(this.form.amountBefore);
    }
    get amountAfterLabel() {
        return this.form.amountAfter === '' || this.form.amountAfter === null ? '--' : String(this.form.amountAfter);
    }
    get carParkLabel() {
        const sub = (this.view && this.view.subType) || '';
        return sub.toLowerCase().indexOf('removing') === 0
            ? 'Number of Car Parks to remove' : 'Number of Car Parks to add';
    }
    get hasJointOwners() {
        return !!this.view && (this.view.jointOwners || []).length > 0;
    }

    /** The difference, so nobody has to do the arithmetic to see which way the price moved. */
    get hasDifference() {
        return this.numberOf(this.form.amountBefore) !== null
            && this.numberOf(this.form.amountAfter) !== null;
    }
    get differenceLine() {
        const before = this.numberOf(this.form.amountBefore);
        const after = this.numberOf(this.form.amountAfter);
        const change = after - before;
        if (change === 0) {
            return 'The two amounts are the same, so this addendum does not change the price.';
        }
        return change > 0
            ? `This addendum increases the amount by ${change.toLocaleString()}.`
            : `This addendum reduces the amount by ${Math.abs(change).toLocaleString()}.`;
    }

    numberOf(value) {
        if (value === '' || value === null || value === undefined) return null;
        const asNumber = Number(value);
        return Number.isFinite(asNumber) ? asNumber : null;
    }

    // Section numbers shift because the middle sections depend on the sub type
    get amountsSectionNumber() {
        const extra = this.view && (this.view.isAboutCarParks || this.view.removesAParty) ? 3 : 2;
        return `${extra}. The amounts`;
    }
    get documentsSectionNumber() {
        let n = 2;
        if (this.view && (this.view.isAboutCarParks || this.view.removesAParty)) n += 1;
        if (this.view && this.view.changesThePrice) n += 1;
        return `${n}. Documents`;
    }
    get confirmedSectionNumber() {
        return this.view && this.view.changesThePrice
            ? '3. The confirmed addendum' : '2. The confirmed addendum';
    }
    get closingLine() {
        const removing = this.view && this.view.removesAParty;
        return removing
            ? 'Closing this task takes the joint owner off the booking, tells Finance to make the '
              + 'change by hand, and closes the ticket.'
            : 'Closing this task tells Finance to make the change by hand and closes the ticket. '
              + 'This lane is not integrated to SAP.';
    }

    // ------------------------------------------------------------------ folders
    get allFolders() {
        return (this.view && this.view.folders) || [];
    }
    get checklistFolders() {
        const mine = Object.values(OUTPUT_FOLDERS);
        return this.allFolders
            .filter((folder) => !mine.includes(folder.name))
            .map((folder) => this.decorate(folder));
    }
    get outputFolders() {
        const wanted = OUTPUT_FOLDERS[this.view ? this.view.openStep : ''];
        return this.allFolders
            .filter((folder) => folder.name === wanted)
            .map((folder) => this.decorate(folder, true));
    }
    get hasFolders() {
        return this.checklistFolders.length > 0;
    }

    decorate(folder, alwaysRequired = false) {
        const required = alwaysRequired || folder.mandatory;
        return {
            ...folder,
            rowClass: folder.hasFile ? 'folder folder_in' : 'folder',
            icon: folder.hasFile ? 'utility:check' : 'utility:upload',
            iconVariant: folder.hasFile ? 'success' : 'warning',
            tag: required ? 'Required' : 'If applicable',
            tagClass: required ? 'tag tag_required' : 'tag'
        };
    }

    // ------------------------------------------------------------------ input handlers
    handleText(event) {
        this.form = { ...this.form, [event.target.dataset.field]: event.target.value };
    }
    handleCombo(event) {
        this.form = { ...this.form, [event.target.dataset.field]: event.detail.value };
    }
    handleRemarks(event) {
        this.remarks = event.target.value;
    }
    handleLookup(event) {
        const chosen = event.detail && event.detail.value;
        this.form = {
            ...this.form,
            approvedBy: Array.isArray(chosen) ? chosen[0] || '' : chosen || ''
        };
    }

    // ------------------------------------------------------------------ uploading
    async handleUpload(event) {
        const input = event.target;
        const documentId = input.dataset.docId;
        const file = input.files && input.files[0];
        if (!file || !documentId) {
            return;
        }
        this.uploading = true;
        this.uploadingName = file.name;
        this.uploadPercent = 0;
        try {
            await uploadFileToFolder({
                documentId,
                file,
                onProgress: (percent) => {
                    this.uploadPercent = Math.round(percent);
                }
            });
            this.view = { ...this.view, folders: await refreshFolders({ recordId: this.recordId }) };
            this.showToast('Uploaded', `${file.name} is in the ${input.label} folder.`, 'success');
        } catch (error) {
            this.showToast('That file did not go up', this.messageOf(error), 'error');
        } finally {
            this.uploading = false;
            this.uploadingName = '';
            try {
                input.value = null;
            } catch (cannotReset) {
                // a file input is not always writable; the next different file still fires change
            }
        }
    }

    // ------------------------------------------------------------------ saving
    get payload() {
        const details = { changeSummary: this.form.changeSummary };
        if (this.view.changesThePrice) {
            details.amountBefore = this.form.amountBefore;
            details.amountAfter = this.form.amountAfter;
        }
        if (this.view.isAboutCarParks) {
            details.carParkCount = this.form.carParkCount;
        }
        if (this.view.removesAParty) {
            details.applicantToRemove = this.form.applicantToRemove;
        }
        return details;
    }

    async handleSaveOnly() {
        this.isSaving = true;
        try {
            await saveDetails({ recordId: this.recordId, details: this.payload });
            this.view = { ...this.view, folders: await refreshFolders({ recordId: this.recordId }) };
            await this.refreshRecord();
            this.showToast('Saved', 'The change is on the ticket. The task is still open.', 'success');
        } catch (error) {
            this.showToast('Not saved', this.messageOf(error), 'error');
        } finally {
            this.isSaving = false;
        }
    }

    async handleComplete() {
        const missing = this.whatIsMissing();
        if (missing.length) {
            this.markTheBlanks();
            this.showToast('Still to do', missing.join('; ') + '.', 'warning');
            return;
        }
        this.isSaving = true;
        try {
            if (this.isVerifyStep) {
                await saveAndCloseVerifyTask({ recordId: this.recordId, details: this.payload });
                this.showToast('Done',
                    'The change is verified. Compliance has been told and the addendum is with Legal.',
                    'success');
            } else if (this.isConfirmStep) {
                const approval = this.view.changesThePrice
                    ? { approvedBy: this.form.approvedBy, approvedOn: this.form.approvedOn }
                    : {};
                await confirmAddendum({
                    recordId: this.recordId, approval, remarks: this.remarks, dgpId: this.clmDgpId
                });
                this.markClmUsed();
                this.showToast('Done',
                    'The addendum is confirmed and has been emailed to the customer. Signing is with CS.',
                    'success');
            } else {
                await recordSigning({
                    recordId: this.recordId,
                    signingDate: this.form.signingDate,
                    uploadDate: this.form.uploadDate
                });
                this.showToast('Done', 'Finance has been told and the ticket is closed.', 'success');
            }
            await this.refreshRecord();
            this.dispatchEvent(new RefreshEvent());
            this.handleCancel();
        } catch (error) {
            this.showToast('That step could not be completed', this.messageOf(error), 'error');
        } finally {
            this.isSaving = false;
        }
    }

    /** Mirrors Case_OtherAddendum.whatIsStillBlank, so the screen and the save agree. */
    whatIsMissing() {
        const missing = [];
        const empty = (value) => value === '' || value === null || value === undefined;
        if (this.isVerifyStep) {
            const blanks = [];
            if (empty(this.form.changeSummary) || !String(this.form.changeSummary).trim()) {
                blanks.push('Change Being Made');
            }
            if (this.view.changesThePrice) {
                if (empty(this.form.amountAfter)) blanks.push('Amount After Change');
                if (empty(this.form.amountBefore)) blanks.push('Amount Before Change');
            }
            if (this.view.isAboutCarParks
                    && (empty(this.form.carParkCount) || Number(this.form.carParkCount) <= 0)) {
                blanks.push('Number of Car Parks');
            }
            if (this.view.removesAParty && empty(this.form.applicantToRemove)) {
                blanks.push('Co-purchaser Being Removed');
            }
            if (blanks.length) {
                missing.push('Fill in ' + this.andList(blanks));
            }
            const unfilled = this.checklistFolders.filter((f) => f.mandatory && !f.hasFile);
            if (unfilled.length) {
                missing.push('Upload ' + this.andList(unfilled.map((f) => f.name)));
            }
        } else if (this.isConfirmStep || this.isSigningStep) {
            const unfilled = this.outputFolders.filter((folder) => !folder.hasFile);
            if (this.isConfirmStep && !this.clmDgpId) {
                missing.push('Generate the addendum and wait for its preview');
            } else if (this.isSigningStep && unfilled.length) {
                missing.push('Upload the ' + unfilled.map((f) => f.name).join(' and the '));
            }
            if (this.isConfirmStep && this.view.changesThePrice) {
                if (empty(this.form.approvedBy)) missing.push('Record who approved the revised amount');
                if (empty(this.form.approvedOn)) missing.push('Set the date it was approved');
            }
            if (this.isSigningStep) {
                if (empty(this.form.signingDate)) missing.push('Set the Signing Date');
                if (empty(this.form.uploadDate)) missing.push('Set the Upload Date');
                if (this.form.signingDate && this.form.uploadDate
                        && this.form.signingDate > this.form.uploadDate) {
                    missing.push('The Signing Date cannot be later than the Upload Date');
                }
                if (this.form.signingDate > this.today || this.form.uploadDate > this.today) {
                    missing.push('Neither date can be in the future');
                }
            }
        }
        return missing;
    }

    markTheBlanks() {
        let first = null;
        this.template
            .querySelectorAll('lightning-input, lightning-textarea, lightning-combobox')
            .forEach((field) => {
                if (typeof field.reportValidity === 'function' && !field.checkValidity()) {
                    field.reportValidity();
                    if (!first) {
                        first = field;
                    }
                }
            });
        if (first && typeof first.focus === 'function') {
            first.focus();
        }
    }

    andList(items) {
        if (items.length < 2) return items[0] || '';
        return items.slice(0, -1).join(', ') + ' and ' + items[items.length - 1];
    }

    async refreshRecord() {
        try {
            const records = [{ recordId: this.recordId }];
            if (this.view && this.view.caseId && this.view.caseId !== this.recordId) {
                records.push({ recordId: this.view.caseId });
            }
            await notifyRecordUpdateAvailable(records);
        } catch (ignored) {
            // the record catches up on its own refresh
        }
    }

    handleCancel() {
        this.dispatchEvent(new CloseActionScreenEvent());
        this.dispatchEvent(new CustomEvent('close', { bubbles: true, composed: true }));
        this.dispatchEvent(new CustomEvent('cancel', { bubbles: true, composed: true }));
    }

    messageOf(error) {
        return error?.body?.message || error?.message || 'Something went wrong.';
    }

    showToast(title, message, variant) {
        const mode = variant === 'success' ? 'dismissable' : 'sticky';
        this.dispatchEvent(new ShowToastEvent({ title, message, variant, mode }));
    }
}