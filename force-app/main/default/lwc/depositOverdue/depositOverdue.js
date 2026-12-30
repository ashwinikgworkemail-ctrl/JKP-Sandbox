import { LightningElement, api } from 'lwc';
import { ShowToastEvent } from 'lightning/platformShowToastEvent';
import { notifyRecordUpdateAvailable } from 'lightning/uiRecordApi';
import load from '@salesforce/apex/DepositOverdueController.load';
import recordCustomerResponse from '@salesforce/apex/DepositOverdueController.recordCustomerResponse';
import createReceipt from '@salesforce/apex/DepositOverdueController.createReceipt';

// The responses route the booking (BRD SW 13.3): the engine acts on them when the task completes.
const RESPONSES = [
    { label: 'No Response', value: 'No Response' },
    { label: 'Not Paying', value: 'Not Paying' },
    { label: 'Requesting Time Extension', value: 'Requesting Time Extension' }
];

export default class DepositOverdue extends LightningElement {
    @api recordId;
    showDepositScreen = true;
    showReceiptScreen = false;
    view;
    response;
    responseOptions = RESPONSES;
    isSubmitting = false;

    isSaving = false;

    connectedCallback() {
        this.refresh();
    }

    async refresh() {
        try {
            this.view = await load({ opportunityId: this.recordId });
        } catch (error) {
            this.toast('Error', this.getErrorMessage(error), 'error');
        }
    }

    get outstandingText() {
        const v = this.view ? this.view.outstanding : null;
        return v === null || v === undefined ? 'not known (no payment schedule)' : Number(v).toLocaleString(undefined, { minimumFractionDigits: 2, maximumFractionDigits: 2 });
    }

    /** Offered as the receipt amount: the deposit still outstanding. */
    get outstandingAmount() {
        return this.view ? this.view.outstanding : null;
    }

    get noOpenTask() {
        return this.view && !this.view.hasOpenTask;
    }
    get canRespond() {
        return this.view && this.view.hasOpenTask;
    }

    get notMine() {
        return this.view && this.view.hasOpenTask && !this.view.taskIsMine;
    }

    get responseDisabled() {
        return !this.canRespond || !this.response || this.isSubmitting;
    }

    get responseHelp() {
        if (this.response === 'Requesting Time Extension') {
            const next = this.view ? this.view.extensionsGranted + 1 : 1;
            return 'Sends extension ' + next + ' for approval. If approved, the deposit is due 7 days after the current due date; if rejected, the offer letter is revoked.';
        }
        if (this.response) {
            return 'Revokes the offer letter: the booking is cancelled, the unit becomes available and the collection account is released.';
        }
        return 'Record what the customer said. The response decides what happens next.';
    }

    handleResponseChange(event) {
        this.response = event.detail.value;
    }

    async handleRecordResponse() {
        this.isSubmitting = true;
        try {
            await recordCustomerResponse({ opportunityId: this.recordId, response: this.response });
            this.toast('Success',
                this.response === 'Requesting Time Extension'
                    ? 'The extension request has been sent for approval.'
                    : 'The response is recorded and the offer letter has been revoked.',
                'success');
            await notifyRecordUpdateAvailable([{ recordId: this.recordId }]);
            this.dispatchEvent(new CustomEvent('close', { bubbles: true, composed: true }));
        } catch (error) {
            this.toast('Error', this.getErrorMessage(error), 'error');
        } finally {
            this.isSubmitting = false;
        }
    }

    handleReceipt() {
        this.showDepositScreen = false;
        this.showReceiptScreen = true;
    }

    handleReceiptBack() {
        this.showReceiptScreen = false;
        this.showDepositScreen = true;
    }

    async handleSaveReceipt() {
        const form = this.template.querySelector('c-receipt-entry-form');
        if (!form || !form.validate()) {
            this.toast('Error', 'Fill in the receipt details marked required, and tick the confirmation.', 'error');
            return;
        }
        this.isSaving = true;
        try {
            await createReceipt({ opportunityId: this.recordId, ...form.receipt });
            this.toast('Success', 'Receipt created. Finance has been asked to confirm it.', 'success');
            await notifyRecordUpdateAvailable([{ recordId: this.recordId }]);
            this.dispatchEvent(new CustomEvent('close', { bubbles: true, composed: true }));
            this.showReceiptScreen = false;
            this.showDepositScreen = true;
        } catch (error) {
            this.toast('Error', this.getErrorMessage(error), 'error');
        } finally {
            this.isSaving = false;
        }
    }

    toast(title, message, variant) {
        this.dispatchEvent(new ShowToastEvent({ title, message, variant }));
    }

    getErrorMessage(error) {
        if (error?.body?.message) {
            return error.body.message;
        }
        if (error?.body?.pageErrors?.length) {
            return error.body.pageErrors.map((e) => e.message).join(', ');
        }
        return error?.message || 'Something went wrong.';
    }
}