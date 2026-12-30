import { LightningElement, api } from 'lwc';
import { CloseActionScreenEvent } from 'lightning/actions';
import { ShowToastEvent } from 'lightning/platformShowToastEvent';
import generateDocument from '@salesforce/apex/DocGenController.generateDocument';
import getStatus from '@salesforce/apex/DocGenController.getStatus';
import getPreviewUrl from '@salesforce/apex/DocGenController.getPreviewUrl';
import sendToCustomer from '@salesforce/apex/DocGenController.sendToCustomer';

const POLL_INTERVAL_MS = 3000;
const MAX_POLL_ATTEMPTS = 40;

export default class TrancheFinalRemainderLetter extends LightningElement {
    @api configKey = 'Tranche_Call_Final_Reminder';

    _recordId;
    isConnected = false;
    hasStarted = false;
    isLoading = false;
    hasPreview = false;
    errorMessage;
    loadingMessage = 'Preparing document...';
    dgpId;
    pollCount = 0;
    pollTimer;
    pdfUrl;

    @api
    get recordId() {
        return this._recordId;
    }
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
            this.startGeneration();
        }
    }

    get isSendDisabled() {
        return !this.hasPreview || this.isLoading;
    }

    async startGeneration() {
        this.clearTimer();
        this.isLoading = true;
        this.hasPreview = false;
        this.pdfUrl = undefined;
        this.errorMessage = undefined;
        this.loadingMessage = 'Generating document...';

        try {
            const result = await generateDocument({
                recordId: this._recordId,
                configKey: this.configKey
            });
            if (!this.isConnected) return;

            if (!result || !result.isSuccess || !result.dgpId) {
                throw new Error(result?.errorMessage || 'Unable to start document generation.');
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
                await this.loadPreview();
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

    async loadPreview() {
        this.loadingMessage = 'Loading document preview...';
        const url = await getPreviewUrl({ recordId: this._recordId, dgpId: this.dgpId });
        if (!this.isConnected) return;
        if (!url) throw new Error('The PDF preview URL was not returned.');

        this.pdfUrl = url;
        this.hasPreview = true;
        this.isLoading = false;
        this.clearTimer();
    }

    async handleSendToCustomer() {

        if (!this._recordId) {
            this.showError('Record ID is missing.');
            return;
        }
        if (!this.hasPreview) {
            this.showError('Please wait until the document preview is ready.');
            return;
        }
        this.isLoading = true;
        this.errorMessage = undefined;
        try {
            await sendToCustomer({ recordId: this._recordId, configKey: this.configKey, dgpId: this.dgpId });
            this.dispatchEvent(new ShowToastEvent({title: 'Success',message: 'Send request completed.',variant: 'success'}));
        } catch (error) {
            if (this.isConnected) this.showError(this.getErrorMessage(error));
        } finally {
            if (this.isConnected) this.isLoading = false;
        }
    }

    handleCancel() {
        this.clearTimer();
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
        this.dispatchEvent(new ShowToastEvent({title: 'Document Generation Error',message,variant: 'error',mode: 'sticky'}));
    }

    getErrorMessage(error) {
        return error?.body?.message || error?.message || 'An unexpected error occurred.';
    }
}