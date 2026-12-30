import { LightningElement, api, track } from 'lwc';
import { ShowToastEvent } from 'lightning/platformShowToastEvent';
import { CloseActionScreenEvent } from 'lightning/actions';
import { notifyRecordUpdateAvailable } from 'lightning/uiRecordApi';
import { RefreshEvent } from 'lightning/refresh';
import LOGO_WHITE from '@salesforce/resourceUrl/Logo_White';
import { uploadFileToFolder } from 'c/sharePointUploader';

import load from '@salesforce/apex/SaleOrderCancellationController.load';
import refreshFolders from '@salesforce/apex/SaleOrderCancellationController.refreshFolders';
import saveDetails from '@salesforce/apex/SaleOrderCancellationController.saveDetails';
import saveAndCloseStep from '@salesforce/apex/SaleOrderCancellationController.saveAndCloseStep';

const INTAKE = 'Raise the Cancellation Request';
const DEED   = 'Draft the Deed of Cancellation';
const PRICE  = 'Approve the Released Unit Price';
const SAP    = 'Update the Unit Price in SAP';
const VERIFY = 'Verify the Refund Beneficiary';
const REFUND = 'Process the Deposit Refund';
const CANCEL = 'Cancel the Sale Order';

const REFUND_LETTER = 'Signed Customer Refund Letter';
const DEED_FOLDER   = 'Deed of Cancellation';

/** The folder each step is there to fill. Everything else on the ticket is reference. */
const FOLDER_FOR_STEP = {
    [INTAKE]: REFUND_LETTER,
    [DEED]:   DEED_FOLDER
};

const TITLES = {
    [INTAKE]: 'Raise the Cancellation',
    [DEED]:   'Draft the Deed of Cancellation',
    [PRICE]:  'Price the Released Unit',
    [SAP]:    'Update the Price in SAP',
    [VERIFY]: 'Verify the Refund Beneficiary',
    [REFUND]: 'Pay the Deposit Refund',
    [CANCEL]: 'Cancel the Sale Order'
};

const BUTTONS = {
    [INTAKE]: 'Save & Send for Approval',
    [DEED]:   'Save & Send the Deed for Approval',
    [PRICE]:  'Approve the Price',
    [SAP]:    'Mark the SAP Price Updated',
    [VERIFY]: 'Save & Confirm the Beneficiary',
    [REFUND]: 'Record the Refund Paid',
    [CANCEL]: 'Cancel the Order & Close the Ticket'
};

/**
 * The one Next Action screen of the Sale Order Cancellation lane. Every task on both routes opens
 * it, and it shows the panel for the step the ticket is actually on.
 *
 * What it will not let through comes from the server, not from here: the blockers list is what
 * Case_SalesOrderCancellation.whatIsStillMissing says, so the screen and the save can never drift
 * apart. The local checks below only save a round trip on the obvious blanks.
 */
export default class SaleOrderCancellationNextAction extends LightningElement {
    @api recordId;
    logoWhite = LOGO_WHITE;

    @track view;
    @track form = {};
    remarks = '';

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
                refundLetterReceivedOn: view.refundLetterReceivedOn || this.today,
                beneficiaryName: view.beneficiaryName || '',
                beneficiaryBank: view.beneficiaryBank || '',
                beneficiaryAccount: view.beneficiaryAccount || '',
                cancellationReason: view.cancellationReason || '',
                revisedUnitPrice: this.blankIfNull(view.revisedUnitPrice),
                unitPriceEffectiveFrom: view.unitPriceEffectiveFrom || this.today,
                refundAmount: this.blankIfNull(view.refundAmount),
                refundDeductions: this.blankIfNull(view.refundDeductions),
                refundDeductionBasis: view.refundDeductionBasis || '',
                beneficiaryVerifiedOn: view.beneficiaryVerifiedOn || this.today,
                refundPaidOn: view.refundPaidOn || this.today,
                refundReference: view.refundReference || '',
                sapSaleOrderReference: view.sapSaleOrderReference || ''
            };
            // The current master price is the sensible starting point for the Head of Sales -
            // BRD SOC 08.6 says they may accept it or enter a revised one.
            if (this.isPriceStep && this.form.revisedUnitPrice === ''
                    && view.unitPriceBeforeRelease !== null
                    && view.unitPriceBeforeRelease !== undefined) {
                this.form.revisedUnitPrice = String(view.unitPriceBeforeRelease);
            }
        } catch (error) {
            this.showToast('This screen could not be loaded', this.messageOf(error), 'error');
        } finally {
            this.isLoading = false;
        }
    }

    blankIfNull(value) {
        return value === null || value === undefined ? '' : String(value);
    }

    get today() {
        return new Date().toISOString().slice(0, 10);
    }

    // ------------------------------------------------------------------ which panel is showing
    get hasStep() {
        return !!this.view && !!this.view.openStep;
    }
    get isIntakeStep() { return this.hasStep && this.view.openStep === INTAKE; }
    get isDeedStep()   { return this.hasStep && this.view.openStep === DEED; }
    get isPriceStep()  { return this.hasStep && this.view.openStep === PRICE; }
    get isSapStep()    { return this.hasStep && this.view.openStep === SAP; }
    get isVerifyStep() { return this.hasStep && this.view.openStep === VERIFY; }
    get isRefundStep() { return this.hasStep && this.view.openStep === REFUND; }
    get isCancelStep() { return this.hasStep && this.view.openStep === CANCEL; }

    get isFinanceStep() {
        return this.isVerifyStep || this.isRefundStep;
    }
    get nothingToDo() {
        return !!this.view && !this.view.openStep;
    }
    get nothingToDoMessage() {
        if (this.view && this.view.isCancellationLane === false) {
            return 'This screen covers Sale Order Cancellations. This ticket is not one, so there '
                + 'is nothing for it to do here.';
        }
        if (this.view && this.view.status === 'Pending Approval') {
            return 'This ticket is with its approvers. Nothing opens here until they answer - '
                + 'watch the Approval History on the ticket.';
        }
        if (this.view && this.view.gateRequired && !this.view.gateCleared) {
            return 'This cancellation is waiting on the resale settlement gate. '
                + (this.view.gateNote || 'The unit has not been re-sold yet.')
                + ' The system re-checks every night and opens the next task by itself on the day '
                + 'it qualifies - nobody has to do anything here.';
        }
        return 'There is no open task on this ticket. Either every step is done, or it is waiting '
            + 'on somebody else. Open the ticket to see where it has got to.';
    }

    get pageTitle() {
        return (this.hasStep && TITLES[this.view.openStep]) || 'Sale Order Cancellation';
    }
    get completeLabel() {
        return (this.hasStep && BUTTONS[this.view.openStep]) || 'Complete';
    }
    get isBusy() {
        return this.isSaving || this.uploading || this.isLoading;
    }
    get canSaveWithoutClosing() {
        return this.isIntakeStep || this.isDeedStep || this.isVerifyStep;
    }

    // ------------------------------------------------------------------ context strip
    get routeLabel()    { return (this.view && this.view.route) || 'Not worked out yet'; }
    get customerLabel() { return (this.view && this.view.customer) || '--'; }
    get bookingLabel()  { return (this.view && this.view.bookingName) || '--'; }
    get unitLabel()     { return (this.view && this.view.unitName) || '--'; }
    get paidLabel()     { return this.moneyOf(this.view && this.view.outgoingAmountPaid); }
    get currentPriceLabel() {
        return this.moneyOf(this.view && this.view.unitPriceBeforeRelease);
    }

    moneyOf(value) {
        if (value === null || value === undefined || value === '') {
            return '--';
        }
        const asNumber = Number(value);
        return Number.isFinite(asNumber) ? asNumber.toLocaleString() : String(value);
    }

    // ------------------------------------------------------------------ the banners
    /** What the server says is still missing on this step. */
    get blockers() {
        return (this.view && this.view.blockers) || [];
    }
    get hasBlockers() {
        return this.blockers.length > 0;
    }

    get showChainWarning() {
        return this.isIntakeStep && !!this.view && this.view.isAfterSpa
            && !this.view.terminationChainComplete;
    }
    get chainWarning() {
        const outstanding = this.view && this.view.terminationChainOutstanding;
        return 'This is an after-SPA cancellation, so the whole reminder and termination chain has '
            + 'to be finished before it can go for approval. '
            + (outstanding
                ? `At the moment ${outstanding}.`
                : 'No Deed of Cancellation ticket has been linked to this booking yet.');
    }
    get showChainCleared() {
        return this.isIntakeStep && !!this.view && this.view.isAfterSpa
            && this.view.terminationChainComplete;
    }

    get showGateBanner() {
        return this.isFinanceStep && !!this.view && this.view.gateRequired;
    }
    get gateIsHolding() {
        return this.showGateBanner && !this.view.gateCleared;
    }
    get gateIsCleared() {
        return this.showGateBanner && this.view.gateCleared;
    }
    get gateHoldingText() {
        return (this.view && this.view.gateNote)
            || 'This unit has not been re-sold yet, so there is nothing to fund the refund with.';
    }
    get gateClearedText() {
        const who = this.view && this.view.resaleBooking;
        const settled = this.moneyOf(this.view && this.view.resaleSettledAmount);
        return who
            ? `${who} settled ${settled} against this unit and signed the SPA, so the refund is released.`
            : 'The resale settlement gate has cleared, so the refund is released.';
    }

    get priceIsNotMine() {
        return this.isPriceStep && !!this.view && !this.view.mayApprovePrice;
    }

    // ------------------------------------------------------------------ folders
    get allFolders() {
        return (this.view && this.view.folders) || [];
    }
    /** The folder this step exists to fill, shown on its own so it cannot be missed. */
    get stepFolders() {
        const wanted = this.hasStep ? FOLDER_FOR_STEP[this.view.openStep] : null;
        if (!wanted) {
            return [];
        }
        return this.allFolders
            .filter((folder) => folder.name === wanted)
            .map((folder) => this.decorate(folder, true));
    }
    get otherFolders() {
        const mine = this.hasStep ? FOLDER_FOR_STEP[this.view.openStep] : null;
        return this.allFolders
            .filter((folder) => folder.name !== mine)
            .map((folder) => this.decorate(folder));
    }
    get hasStepFolders()  { return this.stepFolders.length > 0; }
    get hasOtherFolders() { return this.otherFolders.length > 0; }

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
    handleRemarks(event) {
        this.remarks = event.target.value;
    }

    // ------------------------------------------------------------------ CLM deed
    get caseId() {
        return (this.view && this.view.caseId) || this.recordId;
    }

    async handleClmFiled(event) {
        try {
            this.view = { ...this.view, folders: await refreshFolders({ recordId: this.recordId }) };
        } catch (ignored) {
            // the folder list catches up when the screen is opened again
        }
        this.showToast('Saved', `${event.detail.fileName} is in the Deed of Cancellation folder.`, 'success');
    }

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
    /** Only the fields the open step is responsible for, so one panel never overwrites another. */
    get payload() {
        if (this.isIntakeStep) {
            return {
                refundLetterReceivedOn: this.form.refundLetterReceivedOn,
                beneficiaryName: this.form.beneficiaryName,
                beneficiaryBank: this.form.beneficiaryBank,
                beneficiaryAccount: this.form.beneficiaryAccount,
                cancellationReason: this.form.cancellationReason
            };
        }
        if (this.isDeedStep) {
            return { cancellationReason: this.form.cancellationReason };
        }
        if (this.isPriceStep) {
            return {
                revisedUnitPrice: this.form.revisedUnitPrice,
                unitPriceEffectiveFrom: this.form.unitPriceEffectiveFrom
            };
        }
        if (this.isVerifyStep) {
            return {
                beneficiaryVerifiedOn: this.form.beneficiaryVerifiedOn,
                refundAmount: this.form.refundAmount,
                refundDeductions: this.form.refundDeductions,
                refundDeductionBasis: this.form.refundDeductionBasis
            };
        }
        if (this.isRefundStep) {
            return {
                refundPaidOn: this.form.refundPaidOn,
                refundReference: this.form.refundReference
            };
        }
        if (this.isCancelStep) {
            return { sapSaleOrderReference: this.form.sapSaleOrderReference };
        }
        return {};
    }

    async handleSaveOnly() {
        this.isSaving = true;
        try {
            await saveDetails({ recordId: this.recordId, details: this.payload });
            await this.loadEverything();
            await this.refreshRecord();
            this.showToast('Saved', 'It is on the ticket. The task is still open.', 'success');
        } catch (error) {
            this.showToast('Not saved', this.messageOf(error), 'error');
        } finally {
            this.isSaving = false;
        }
    }

    async handleComplete() {
        const missing = this.whatIsMissingLocally();
        if (missing.length) {
            this.markTheBlanks();
            this.showToast('Still to do', missing.join('; ') + '.', 'warning');
            return;
        }
        this.isSaving = true;
        try {
            await saveAndCloseStep({
                recordId: this.recordId,
                details: this.payload,
                remarks: this.remarks
            });
            this.showToast('Done', this.doneMessage, 'success');
            await this.refreshRecord();
            this.dispatchEvent(new RefreshEvent());
            this.handleCancel();
        } catch (error) {
            this.showToast('That step could not be completed', this.messageOf(error), 'error');
            // The server may have refused for a reason the screen did not know about yet.
            await this.loadEverything();
        } finally {
            this.isSaving = false;
        }
    }

    get doneMessage() {
        if (this.isIntakeStep) {
            return this.view.isAfterSpa
                ? 'Sent to the Head of Sales, the CFO and the Sector Head. All three have to approve.'
                : 'Sent to the Head of Sales for approval.';
        }
        if (this.isDeedStep) {
            return 'The deed is with the CFO and the Sector Head - whichever answers first carries it.';
        }
        if (this.isPriceStep) {
            return 'The price is approved and written to inventory. Finance has been asked to put '
                + 'it into SAP, and the ticket now waits for the unit to be re-sold.';
        }
        if (this.isVerifyStep) {
            return 'The beneficiary is verified. The deposit refund is next.';
        }
        if (this.isRefundStep) {
            return 'The refund is recorded. The Head of Sales has been told and the sale order '
                + 'cancellation is open.';
        }
        if (this.isCancelStep) {
            return 'The cancellation has gone to SAP and the ticket is closed.';
        }
        return 'Done.';
    }

    /**
     * The obvious blanks, caught here to save a round trip. The server has the real rule set and
     * will refuse anything this misses - including the resale gate, which nothing here can wave
     * through.
     */
    whatIsMissingLocally() {
        const missing = [];
        const empty = (v) => v === '' || v === null || v === undefined;

        if (this.isIntakeStep) {
            const blanks = [];
            if (empty(this.form.refundLetterReceivedOn)) blanks.push('Refund Letter Received On');
            if (empty(this.form.beneficiaryName))    blanks.push('Beneficiary Name');
            if (empty(this.form.beneficiaryBank))    blanks.push('Beneficiary Bank');
            if (empty(this.form.beneficiaryAccount)) blanks.push('Beneficiary Account');
            if (blanks.length) {
                missing.push('Fill in ' + this.andList(blanks));
            }
            const unfilled = this.stepFolders.filter((f) => !f.hasFile);
            if (unfilled.length) {
                missing.push('Upload the ' + unfilled.map((f) => f.name).join(' and the '));
            }
            if (this.form.refundLetterReceivedOn > this.today) {
                missing.push('The refund letter cannot have been received in the future');
            }
        } else if (this.isDeedStep) {
            if (empty(this.form.cancellationReason) || !String(this.form.cancellationReason).trim()) {
                missing.push('Record the cancellation reason the deed is drafted on');
            }
            const unfilled = this.stepFolders.filter((f) => !f.hasFile);
            if (unfilled.length) {
                missing.push('Attach the ' + unfilled.map((f) => f.name).join(' and the '));
            }
        } else if (this.isPriceStep) {
            if (empty(this.form.revisedUnitPrice) || Number(this.form.revisedUnitPrice) <= 0) {
                missing.push('Set the price this unit goes back on sale at');
            }
            if (empty(this.form.unitPriceEffectiveFrom)) {
                missing.push('Set the date the new price takes effect');
            }
        } else if (this.isVerifyStep) {
            if (empty(this.form.beneficiaryVerifiedOn)) {
                missing.push('Set the date you verified the beneficiary');
            }
            if (empty(this.form.refundAmount)) {
                missing.push('Record the refund amount');
            }
            const deducted = Number(this.form.refundDeductions);
            if (Number.isFinite(deducted) && deducted !== 0
                    && (empty(this.form.refundDeductionBasis)
                        || !String(this.form.refundDeductionBasis).trim())) {
                missing.push('Say what the deductions are for');
            }
            if (this.form.beneficiaryVerifiedOn > this.today) {
                missing.push('The verification date cannot be in the future');
            }
        } else if (this.isRefundStep) {
            if (empty(this.form.refundPaidOn)) {
                missing.push('Set the date the refund was paid');
            }
            if (empty(this.form.refundReference) || !String(this.form.refundReference).trim()) {
                missing.push('Record the payment reference');
            }
            if (this.form.refundPaidOn > this.today) {
                missing.push('The refund cannot have been paid in the future');
            }
        } else if (this.isCancelStep) {
            if (empty(this.form.sapSaleOrderReference)
                    || !String(this.form.sapSaleOrderReference).trim()) {
                missing.push('Put the SAP sale order reference on the ticket');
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