import { LightningElement, api } from 'lwc';
import { CloseActionScreenEvent } from 'lightning/actions';
import { ShowToastEvent } from 'lightning/platformShowToastEvent';
import getCostSheets from '@salesforce/apex/OfferLetterIssueController.getCostSheets';
import generateCostSheetLetter from '@salesforce/apex/DocGenController.generateCostSheetLetter';
import sendToCustomer from '@salesforce/apex/DocGenController.sendToCustomer';
import deleteGeneratedFiles from '@salesforce/apex/DocGenController.deleteGeneratedFiles';
import getStatus from '@salesforce/apex/DocGenController.getStatus';
import getPreviewUrl from '@salesforce/apex/DocGenController.getPreviewUrl';

const CONFIG_KEY = 'Cost_Sheet_Letter';
const POLL_INTERVAL_MS = 3000;
const MAX_POLL_ATTEMPTS = 40;

/**
 * Generate Cost Sheet: Sales picks one of the booking's cost sheets and gets the Cost Sheet letter
 * for it - as often as they need - and can then send it to the customer.
 */
export default class OfferLetterDraft extends LightningElement {
    _recordId;
    isConnected = false;
    hasStarted = false;
    isLoading = false;
    loadingMessage = 'Loading the cost sheets...';
    errorMessage;
    screen;
    selectedId;
    dgpId;
    pollCount = 0;
    pollTimer;
    pdfUrl;

    @api
    get recordId() { return this._recordId; }
    set recordId(value) {
        this._recordId = value;
        this.tryStart();
    }

    connectedCallback() {
        this.isConnected = true;
        this.tryStart();
    }

    disconnectedCallback() {
        this.isConnected = false;
        this.clearTimer();
    }

    tryStart() {
        if (this._recordId && this.isConnected && !this.hasStarted) {
            this.hasStarted = true;
            this.load();
        }
    }

    async load() {
        this.isLoading = true;
        try {
            this.screen = await getCostSheets({ recordId: this._recordId });
        } catch (error) {
            this.showError(this.getErrorMessage(error));
        } finally {
            if (this.isConnected) this.isLoading = false;
        }
    }

    get atNegotiation() { return this.screen && this.screen.atNegotiation === true; }
    get notAtNegotiation() { return this.screen && this.screen.atNegotiation !== true; }
    get stageName() { return this.screen ? this.screen.stageName : ''; }
    get hasCostSheets() { return this.rows.length > 0; }
    get noCostSheets() { return this.atNegotiation && !this.hasCostSheets; }
    get showPicker() { return this.atNegotiation && this.hasCostSheets && !this.pdfUrl; }

    get rows() {
        const sheets = this.screen && this.screen.costSheets ? this.screen.costSheets : [];
        return sheets.map((c) => ({
            ...c,
            key: c.costSheetId,
            selected: c.costSheetId === this.selectedId,
            available: !c.unavailableReason,
            disabled: !!c.unavailableReason,
            describe: c.paymentScheme || ''
        }));
    }

    get isGenerateDisabled() {
        const chosen = this.rows.find((r) => r.selected);
        return !chosen || !chosen.available || this.isLoading;
    }

    handleSelect(event) {
        this.selectedId = event.target.value;
    }

    async handleGenerate() {
        this.clearTimer();
        this.isLoading = true;
        this.errorMessage = undefined;
        this.pdfUrl = undefined;
        this.loadingMessage = 'Generating the cost sheet...';
        try {
            const result = await generateCostSheetLetter({ recordId: this._recordId, costSheetId: this.selectedId });
            if (!this.isConnected) return;
            if (!result || !result.isSuccess || !result.dgpId) {
                throw new Error(result?.errorMessage || 'Unable to start the cost sheet.');
            }
            this.dgpId = result.dgpId;
            this.pollCount = 0;
            await this.checkGenerationStatus();
        } catch (error) {
            if (this.isConnected) this.showError(this.getErrorMessage(error));
        }
    }

    async checkGenerationStatus() {
        if (!this.isConnected || !this.dgpId) return;
        try {
            this.loadingMessage = 'Waiting for the document to be generated...';
            const res = await getStatus({ dgpId: this.dgpId });
            if (!this.isConnected) return;
            if (res.status === 'Success') {
                this.loadingMessage = 'Loading document preview...';
                const url = await getPreviewUrl({ recordId: this._recordId, dgpId: this.dgpId });
                if (!this.isConnected) return;
                if (!url) throw new Error('The PDF preview URL was not returned.');
                this.pdfUrl = url;
                this.isLoading = false;
                return;
            }
            if (res.status === 'Failure') {
                throw new Error('Document generation failed. ' + (res.message || 'Check the DGP record.'));
            }
            this.pollCount += 1;
            if (this.pollCount >= MAX_POLL_ATTEMPTS) {
                throw new Error('Document generation timed out. Check the DGP record and generated files.');
            }
            this.pollTimer = setTimeout(() => {
                this.pollTimer = undefined;
                this.checkGenerationStatus();
            }, POLL_INTERVAL_MS);
        } catch (error) {
            if (this.isConnected) this.showError(this.getErrorMessage(error));
        }
    }

    /** Back to the list, to generate a letter for another cost sheet. */
    handleAnother() {
        this.clearTimer();
        this.pdfUrl = undefined;
        this.dgpId = undefined;
        this.errorMessage = undefined;
    }

    async handleSend() {
        this.isLoading = true;
        this.errorMessage = undefined;
        this.loadingMessage = 'Sending to the customer...';
        try {
            await sendToCustomer({ recordId: this._recordId, configKey: CONFIG_KEY, dgpId: this.dgpId });
            if (!this.isConnected) return;
            this.isLoading = false;
            this.dispatchEvent(new ShowToastEvent({ title: 'Cost sheet sent', message: 'The cost sheet was sent to the customer.', variant: 'success' }));
            this.handleClose();
        } catch (error) {
            if (this.isConnected) this.showError(this.getErrorMessage(error));
        }
    }

    async handleClose() {
        this.clearTimer();
        // Remove the generated PDF and its payload file from Salesforce; closing must never be blocked by it
        if (this.dgpId) {
            try {
                await deleteGeneratedFiles({ recordId: this._recordId, dgpId: this.dgpId });
            } catch (error) {
                // clean-up only
            }
            this.dgpId = undefined;
        }
        this.dispatchEvent(new CloseActionScreenEvent());
    }

    clearTimer() {
        if (this.pollTimer) {
            clearTimeout(this.pollTimer);
            this.pollTimer = undefined;
        }
    }

    showError(message) {
        this.clearTimer();
        this.isLoading = false;
        this.errorMessage = message;
        this.dispatchEvent(new ShowToastEvent({ title: 'Cost sheet not generated', message, variant: 'error' }));
    }

    getErrorMessage(error) {
        return error?.body?.message || error?.message || 'An unexpected error occurred.';
    }
}