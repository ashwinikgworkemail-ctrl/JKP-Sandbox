import { LightningElement, api } from 'lwc';
import { CloseActionScreenEvent } from 'lightning/actions';
import { ShowToastEvent } from 'lightning/platformShowToastEvent';
import generateDocument from '@salesforce/apex/DocGenController.generateDocument';
import getStatus from '@salesforce/apex/DocGenController.getStatus';
import getPreviewUrl from '@salesforce/apex/DocGenController.getPreviewUrl';
import sendToCustomer from '@salesforce/apex/DocGenController.sendToCustomer';
import generateAttestation from '@salesforce/apex/DocGenController.generateAttestation';
import deleteGeneratedFiles from '@salesforce/apex/DocGenController.deleteGeneratedFiles';

const POLL_INTERVAL_MS = 3000;
const MAX_POLL_ATTEMPTS = 40;

export default class AttestationDocument extends LightningElement {

    @api recordId;
    @api configKey = 'Attestation';

    isConnected = false;
    isLoading = false;
    hasPreview = false;
    showPreviewStep = false;

    errorMessage;
    loadingMessage = 'Preparing Attestation document...';

    dgpId;
    pollCount = 0;
    pollTimer;
    pdfUrl;

    signatoryId;
    signatoryName;
    signatoryRole;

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
  
    lawyerId;             

    get isGenerateDisabled() { return !this.lawyerId || !this.signatoryId; }

    handleLawyerSelect(event) {
        if (event.detail.lawyerId !== this.lawyerId) { this.resetPreview(); }
        this.lawyerId = event.detail.lawyerId;
    }
    handleLawyerClear() {
        this.lawyerId = undefined;
        this.resetPreview();
        this.showPreviewStep = false;
    }
    // Signatory selected
    handleSignatorySelect(event) {
        const newId = event.detail.signatoryId;

        if (newId !== this.signatoryId) {
            this.resetPreview();
        }

        this.signatoryId = newId;
        this.signatoryName = event.detail.signatoryName;
        this.signatoryRole = event.detail.signatoryRole;
    }

    // Signatory cleared
    handleSignatoryClear() {
        this.signatoryId = undefined;
        this.signatoryName = undefined;
        this.signatoryRole = undefined;

        this.resetPreview();
        this.showPreviewStep = false;
    }

    // Generate button clicked
    handleGenerate(event) {
        
        this.startGeneration();
    }

    handleBack() {
        this.resetPreview();
        this.showPreviewStep = false;
    }

    resetPreview() {
        this.clearTimer();

        this.dgpId = undefined;
        this.pdfUrl = undefined;
        this.hasPreview = false;
        this.isLoading = false;
        this.errorMessage = undefined;
        this.pollCount = 0;
    }

    // Start document generation
    async startGeneration() {

        if (!this.recordId) {
            this.showError('Record ID is missing.');
            return;
        }

        if (!this.lawyerId) {
            this.showError('Please select a lawyer first.');
            return;
        }
        if (!this.signatoryId) {
            this.showError('Please select a signatory first.');
            return;
        }

        this.resetPreview();
        this.showPreviewStep = true;
        this.isLoading = true;
        this.loadingMessage = 'Generating Attestation document...';

        try {
            const result = await generateAttestation({
                recordId: this.recordId,
                lawyerId: this.lawyerId,
                signatoryId: this.signatoryId
            });
  

            if (!this.isConnected) return;

            if (!result || !result.isSuccess || !result.dgpId) {
                throw new Error(
                    result?.errorMessage ||
                    'Unable to start Attestation generation.'
                );
            }

            this.dgpId = result.dgpId;
            this.pollCount = 0;

            await this.checkGenerationStatus();

        } catch (error) {
            if (this.isConnected) {
                this.showError(this.getErrorMessage(error));
            }
        }
    }

    // Check DGP generation status
    async checkGenerationStatus() {

        if (!this.isConnected || !this.dgpId) return;

        try {
            this.loadingMessage =
                'Waiting for Attestation document generation...';

            const res = await getStatus({
                dgpId: this.dgpId
            });

            if (!this.isConnected) return;

            if (res.status === 'Success') {
                await this.loadPreview();
                return;
            }

            if (res.status === 'Failure') {
                throw new Error(
                    'Attestation generation failed. ' +
                    (res.message || 'Check the DGP record.')
                );
            }

            this.pollCount++;

            if (this.pollCount >= MAX_POLL_ATTEMPTS) {
                throw new Error(
                    'Document generation timed out. ' +
                    'Please check the DGP record.'
                );
            }

            this.pollTimer = setTimeout(() => {
                this.pollTimer = undefined;
                this.checkGenerationStatus();
            }, POLL_INTERVAL_MS);

        } catch (error) {
            if (this.isConnected) {
                this.showError(this.getErrorMessage(error));
            }
        }
    }

    // Load generated PDF
    async loadPreview() {

        this.loadingMessage = 'Loading Attestation preview...';

        const url = await getPreviewUrl({
            recordId: this.recordId,
            dgpId: this.dgpId
        });

        if (!this.isConnected) return;

        if (!url) {
            throw new Error('PDF preview URL was not returned.');
        }

        this.pdfUrl = url;
        this.hasPreview = true;
        this.isLoading = false;

        this.clearTimer();
    }

    // Send generated document
    async handleSendToCustomer() {

        if (!this.hasPreview) {
            this.showError(
                'Please wait until the document preview is ready.'
            );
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

            this.dispatchEvent(
                new ShowToastEvent({
                    title: 'Success',
                    message: 'Attestation document sent successfully.',
                    variant: 'success'
                })
            );

            await this.handleCancel();

        } catch (error) {
            if (this.isConnected) {
                this.showError(this.getErrorMessage(error));
            }
        } finally {
            if (this.isConnected) {
                this.isLoading = false;
            }
        }
    }

    // Close action
    async handleCancel() {

        this.clearTimer();

        const currentDgpId = this.dgpId;
        this.dgpId = undefined;

        await this.removeGeneratedFiles(currentDgpId);

        this.dispatchEvent(
            new CustomEvent('close', {
                bubbles: true,
                composed: true
            })
        );

        this.dispatchEvent(new CloseActionScreenEvent());
    }

    // Delete temporary generated files
    async removeGeneratedFiles(dgpId) {

        if (!dgpId || !this.recordId) return;

        try {
            await deleteGeneratedFiles({
                recordId: this.recordId,
                dgpId
            });
        } catch (error) {
            console.error(
                'Error deleting generated files:',
                this.getErrorMessage(error)
            );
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

        this.dispatchEvent(
            new ShowToastEvent({
                title: 'Attestation Generation Error',
                message,
                variant: 'error',
                mode: 'sticky'
            })
        );
    }

    getErrorMessage(error) {
        return error?.body?.message ||
            error?.message ||
            'An unexpected error occurred.';
    }
}