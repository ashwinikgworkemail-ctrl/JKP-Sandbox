import { LightningElement, api, track } from 'lwc';
import { ShowToastEvent } from 'lightning/platformShowToastEvent';
import { CloseActionScreenEvent } from 'lightning/actions';
import { notifyRecordUpdateAvailable } from 'lightning/uiRecordApi';
import { RefreshEvent } from 'lightning/refresh';
import LOGO_WHITE from '@salesforce/resourceUrl/Logo_White';
import load from '@salesforce/apex/DOAConfirmPaymentController.load';
import confirmPayment from '@salesforce/apex/DOAConfirmPaymentController.confirmPayment';

export default class DoaConfirmPayment extends LightningElement {
    @api recordId; // Next Action hands over the Case; the Task works too
    logoWhite = LOGO_WHITE;
    pageTitle = 'Confirm Payment (Deed of Assignment)';

    @track pendingAmount = null;
    @track interestAmount = null;
    @track settlementType = '';
    @track currencyCode = '';
    @track receiptOptions = [];
    @track receiptId = '';
    @track remarks = '';
    @track hasOpportunity = false;

    resolvedCaseId = null;
    isLoading = false;
    isSaving = false;

    get hasNoReceipts() {
        return !this.receiptOptions.length;
    }

    // Nothing to confirm against means nothing to submit
    get cannotSubmit() {
        return this.isSaving || !this.hasOpportunity || this.hasNoReceipts;
    }

    get pendingDisplay() {
        return this.money(this.pendingAmount);
    }

    get interestDisplay() {
        return this.money(this.interestAmount);
    }

    get settlementDisplay() {
        return this.settlementType || '—';
    }

    money(value) {
        if (value === null || value === undefined) {
            return '—';
        }
        const amount = Number(value).toLocaleString(undefined, {
            minimumFractionDigits: 2,
            maximumFractionDigits: 2
        });
        return this.currencyCode ? `${this.currencyCode} ${amount}` : amount;
    }

    connectedCallback() {
        if (this.recordId) {
            this.loadExistingData();
        }
    }

    async loadExistingData() {
        this.isLoading = true;
        try {
            const data = await load({ recordId: this.recordId });
            if (data) {
                this.resolvedCaseId = data.caseId;
                this.pendingAmount  = data.pendingAmount;
                this.interestAmount = data.interestAmount;
                this.settlementType = data.settlementType || '';
                this.currencyCode   = data.currencyCode || '';
                this.hasOpportunity = data.hasOpportunity === true;
                this.receiptOptions = data.receipts || [];
                this.receiptId      = data.receiptId || '';
                this.remarks        = data.remarks || '';
            }
        } catch (error) {
            console.error('Error loading the payment details:', error);
            this.showToast('Error', this.messageOf(error, 'Unable to load the payment details.'), 'error');
        } finally {
            this.isLoading = false;
        }
    }

    handleReceiptChange(e) { this.receiptId = e.detail.value; }
    handleRemarksChange(e) { this.remarks = e.target.value; }

    async handleSubmit() {
        if (!this.receiptId) {
            const combo = this.template.querySelector('[data-id="receipt"]');
            if (combo) {
                combo.reportValidity();
                combo.focus();
            }
            this.showToast('Validation Error', 'Please complete: Receipt.', 'error');
            return;
        }

        this.isSaving = true;
        try {
            const savedCaseId = await confirmPayment({
                recordId: this.recordId,
                receiptId: this.receiptId,
                remarks: this.remarks
            });

            const recordsToNotify = [{ recordId: this.recordId }];
            const targetCaseId = savedCaseId || this.resolvedCaseId;
            if (targetCaseId && targetCaseId !== this.recordId) {
                recordsToNotify.push({ recordId: targetCaseId });
            }
            await notifyRecordUpdateAvailable(recordsToNotify);
            this.dispatchEvent(new RefreshEvent());

            this.showToast('Success', 'Payment confirmed and the task completed.', 'success');
            this.handleCancel();

        } catch (error) {
            console.error('Confirm Payment error:', error);
            this.showToast('Error', this.messageOf(error, 'Error confirming the payment.'), 'error');
        } finally {
            this.isSaving = false;
        }
    }

    messageOf(error, fallback) {
        if (error?.body?.message) {
            return error.body.message;
        }
        if (error?.message) {
            return error.message;
        }
        return fallback;
    }

    handleCancel() {
        this.dispatchEvent(new CloseActionScreenEvent());
        this.dispatchEvent(new CustomEvent('close', { bubbles: true, composed: true }));
        this.dispatchEvent(new CustomEvent('cancel', { bubbles: true, composed: true }));
    }

    showToast(title, message, variant) {
        this.dispatchEvent(new ShowToastEvent({ title, message, variant }));
    }
}