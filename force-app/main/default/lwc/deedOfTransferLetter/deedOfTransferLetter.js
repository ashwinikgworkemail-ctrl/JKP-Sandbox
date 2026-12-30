import { LightningElement, api } from 'lwc';
import { CloseActionScreenEvent } from 'lightning/actions';
import { ShowToastEvent } from 'lightning/platformShowToastEvent';
import generateDocument from '@salesforce/apex/DocGenController.generateDocument';
import getStatus from '@salesforce/apex/DocGenController.getStatus';
import getPreviewUrl from '@salesforce/apex/DocGenController.getPreviewUrl';
import sendToCustomer from '@salesforce/apex/DocGenController.sendToCustomer';
import deleteGeneratedFiles from '@salesforce/apex/DocGenController.deleteGeneratedFiles';
import completeTask from '@salesforce/apex/DocGenController.completeTask';
const POLL_INTERVAL_MS = 3000;
const MAX_POLL_ATTEMPTS = 40;

export default class DeedOfTransferLetter extends LightningElement {
    @api recordId;
    @api configKey = 'Deed_Of_Transfer';
    @api taskId;
    isConnected = false;
    isLoading = false;
    hasPreview = false;
    errorMessage;
    loadingMessage = 'Preparing document...';
    dgpId;
    pollCount = 0;
    pollTimer;
    pdfUrl;
    lawyerId;
    deedNumber;
    showPreviewStep = false;

    connectedCallback() {
        this.isConnected = true;
    }

    disconnectedCallback() {
        this.isConnected = false;
        this.clearTimer();
    }

    get pickerClass() {
        return this.showPreviewStep ? 'slds-hide' : '';
    }

    get isSendDisabled() {
        return !this.hasPreview || this.isLoading;
    }

    // ---------- Lawyer picker events ----------
    handleLawyerSelect(event) {
        const newId = event.detail.lawyerId;
        if (newId !== this.lawyerId) {
            this.resetPreview();
        }
        this.lawyerId = newId;
        this.deedNumber = event.detail.deedNumber;
    }

    handleLawyerClear() {
        this.lawyerId = undefined;
        this.deedNumber = undefined;
        this.resetPreview();
        this.showPreviewStep = false;
    }

    handleGenerate(event) {
        this.lawyerId = event.detail.lawyerId;
        this.deedNumber = event.detail.deedNumber;
        this.startGeneration();
    }

    resetPreview() {
        this.clearTimer();
        this.dgpId = undefined;
        this.pdfUrl = undefined;
        this.hasPreview = false;
        this.isLoading = false;
        this.errorMessage = undefined;
    }

    // ---------- Generation ----------
    async startGeneration() {
        if (!this.recordId) {
            this.showError('Record ID is missing.');
            return;
        }
        if (!this.lawyerId) {
            this.showError('Please select a lawyer first.');
            return;
        }

        this.resetPreview();
        this.showPreviewStep = true;
        this.isLoading = true;
        this.loadingMessage = 'Generating document...';

        try {
            const result = await generateDocument({
                recordId: this.recordId,
                configKey: this.configKey,
                lawyerId: this.lawyerId,
                deedNumber: this.deedNumber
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
        const url = await getPreviewUrl({ recordId: this.recordId, dgpId: this.dgpId });
        if (!this.isConnected) return;
        if (!url) throw new Error('The PDF preview URL was not returned.');

        this.pdfUrl = url;
        this.hasPreview = true;
        this.isLoading = false;
        this.clearTimer();
    }

    // ---------- Send / Close ----------
    async handleSendToCustomer() {
        if (!this.hasPreview) {
            this.showError('Please wait until the document preview is ready.');
            return;
        }
        this.isLoading = true;
        this.errorMessage = undefined;
        try {
            await sendToCustomer({
                recordId: this.recordId,
                configKey: this.configKey,
                dgpId: this.dgpId
            });
            // 2. Complete the task
            try {
                await completeTask({ caseId: this.recordId, taskId: this.taskId, configKey: this.configKey });
            } catch (error) {
                if (this.isConnected) {
                    this.showError('Document was sent, but the task could not be marked Completed: '
                        + this.getErrorMessage(error));
                }
                return;
            }
            this.dispatchEvent(new ShowToastEvent({
                title: 'Success', message: 'Send request completed.', variant: 'success'
            }));
            await this.handleCancel();
        } catch (error) {
            if (this.isConnected) this.showError(this.getErrorMessage(error));
        } finally {
            if (this.isConnected) this.isLoading = false;
        }
    }
    
    async handleCancel() {
        this.clearTimer();
        const dgpId = this.dgpId;
        this.dgpId = undefined;
        await this.removeGeneratedFiles(dgpId);
        this.dispatchEvent(new CustomEvent('close', { bubbles: true, composed: true }));
        this.dispatchEvent(new CloseActionScreenEvent());
    }
    // Removes the generated PDF and its payload file from Salesforce; it never blocks the screen
    async removeGeneratedFiles(dgpId) {
        if (!dgpId || !this.recordId) return;
        try {
            await deleteGeneratedFiles({ recordId: this.recordId, dgpId });
        } catch (error) {
            this.clearTimer();
        }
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
        this.dispatchEvent(new ShowToastEvent({
            title: 'Document Generation Error', message, variant: 'error', mode: 'sticky'
        }));
    }

    getErrorMessage(error) {
        return error?.body?.message || error?.message || 'An unexpected error occurred.';
    }
    handleBack() {
        this.resetPreview();          
        this.showPreviewStep = false; 
    }
}