import { LightningElement, api } from 'lwc';
import { CloseActionScreenEvent } from 'lightning/actions';
import { ShowToastEvent } from 'lightning/platformShowToastEvent';
import getGeneratedPdfPreviewUrl from '@salesforce/apex/OfferLetterGenerationController.getGeneratedPdfPreviewUrl';
import generateOfferLetter from '@salesforce/apex/OfferLetterGenerationController.generateOfferLetter';
import getDGPStatus  from '@salesforce/apex/OfferLetterGenerationController.getDGPStatus';
//import getGeneratedPdfBase64  from '@salesforce/apex/OfferLetterGenerationController.getGeneratedPdfBase64';
import sendToCustomer from '@salesforce/apex/OfferLetterGenerationController.sendToCustomer';

const POLL_INTERVAL_MS = 3000;
const MAX_POLL_ATTEMPTS = 40;

export default class OfferLetter extends LightningElement {
    _recordId;
    _isComponentConnected = false;

    hasStarted = false;
    isLoading = false;
    hasPreview = false;

    errorMessage;
    loadingMessage = 'Preparing offer letter...';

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

        if (
            value &&
            this._isComponentConnected &&
            !this.hasStarted
        ) {
            this.hasStarted = true;
            this.startGeneration();
        }
    }

    connectedCallback() {
        this._isComponentConnected = true;

        if (this._recordId && !this.hasStarted) {
            this.hasStarted = true;
            this.startGeneration();
        }
    }

    disconnectedCallback() {
        this._isComponentConnected = false;
        this.clearTimer();
        this.releasePdfUrl();
    }
    get isSendDisabled() {
        return !this.hasPreview || this.isLoading;
    }
    async startGeneration() {
        debugger;
        if (!this._recordId || this.isLoading) {
            return;
        }

        this.clearTimer();
        this.releasePdfUrl();

        this.isLoading = true;
        this.hasPreview = false;
        this.errorMessage = undefined;
        this.loadingMessage = 'Generating offer letter...';

        try {
            const result = await generateOfferLetter({
                opportunityId: this._recordId
            });

            if (!this._isComponentConnected) {
                return;
            }

            if (!result || !result.isSuccess || !result.dgpId) {
                throw new Error(
                    result?.errorMessage ||
                    'Unable to start offer letter generation.'
                );
            }

            this.dgpId = result.dgpId;
            this.pollCount = 0;

            console.log('Offer letter DGP ID:', this.dgpId);

            await this.checkGenerationStatus();

        } catch (error) {
            console.error('Offer letter generation error:', error);

            if (this._isComponentConnected) {
                this.showError(this.getErrorMessage(error));
            }
        }
    }

    // --------------------------------------------------
    // Poll Document Generation Process
    // --------------------------------------------------

    async checkGenerationStatus() {
        debugger;
        if (!this._isComponentConnected || !this.dgpId) {
            return;
        }

        try {
            this.loadingMessage =  'Waiting for the document to be generated...';

            const status = await getDGPStatus({
                dgpId: this.dgpId
            });

            if (!this._isComponentConnected) {
                return;
            }

            console.log('DGP ID:', this.dgpId);
            console.log('DGP status:', status);

            if (status === 'Success') {
                await this.loadGeneratedPdf();
                return;
            }

            if (status === 'Failure') {
                throw new Error(
                    'CLM document generation failed. Check the DGP record and ResponseText.'
                );
            }

            this.pollCount += 1;

            if (this.pollCount >= MAX_POLL_ATTEMPTS) {
                throw new Error(
                    'Document generation timed out. Check the DGP record and generated files.'
                );
            }

            this.pollTimer = setTimeout(() => {
                this.pollTimer = undefined;
                this.checkGenerationStatus();
            }, POLL_INTERVAL_MS);

        } catch (error) {
            console.error('DGP status check error:', error);

            if (this._isComponentConnected) {
                this.showError(this.getErrorMessage(error));
            }
        }
    }

    // --------------------------------------------------
    // Retrieve PDF and Display in Iframe
    // --------------------------------------------------

    async loadGeneratedPdf() {
    this.loadingMessage = 'Loading document preview...';

    const previewUrl = await getGeneratedPdfPreviewUrl({
        opportunityId: this._recordId,
        dgpId: this.dgpId
    });

    if (!this._isComponentConnected) {
        return;
    }

    if (!previewUrl) {
        throw new Error('The PDF preview URL was not returned.');
    }

    // Use a Salesforce-relative URL instead of a blob: URL.
    this.releasePdfUrl();
    this.pdfUrl = previewUrl;

    this.hasPreview = true;
    this.isLoading = false;

    this.clearTimer();

    console.log('Salesforce PDF preview URL:', this.pdfUrl);
}

    // --------------------------------------------------
    // Send Offer Letter to Customer
    // --------------------------------------------------

    async handleSendToCustomer() {
        if (!this._recordId) {
            this.showError('Opportunity record ID is missing.');
            return;
        }

        if (!this.hasPreview) {
            this.showError(
                'Please wait until the offer letter preview is ready.'
            );
            return;
        }

        this.isLoading = true;
        this.errorMessage = undefined;

        try {
            await sendToCustomer({
                opportunityId: this._recordId
            });

            if (!this._isComponentConnected) {
                return;
            }

            this.dispatchEvent(
                new ShowToastEvent({
                    title: 'Success',
                    message: 'Offer letter send request completed.',
                    variant: 'success'
                })
            );

        } catch (error) {
            console.error('Send offer letter error:', error);

            if (this._isComponentConnected) {
                this.showError(this.getErrorMessage(error));
            }

        } finally {
            if (this._isComponentConnected) {
                this.isLoading = false;
            }
        }
    }

    // --------------------------------------------------
    // Cancel and Cleanup
    // --------------------------------------------------

    handleCancel() {
        this.clearTimer();
        this.releasePdfUrl();

        this.dispatchEvent(new CloseActionScreenEvent());
    }

    clearTimer() {
        if (this.pollTimer) {
            clearTimeout(this.pollTimer);
            this.pollTimer = undefined;
        }
    }

    releasePdfUrl() {
        if (this.pdfUrl) {
            window.URL.revokeObjectURL(this.pdfUrl);
            this.pdfUrl = undefined;
        }
    }

    // --------------------------------------------------
    // Error Handling
    // --------------------------------------------------

    showError(message) {
        this.clearTimer();

        this.isLoading = false;
        this.errorMessage = message;

        this.dispatchEvent(
            new ShowToastEvent({
                title: 'Offer Letter Error',
                message,
                variant: 'error',
                mode: 'sticky'
            })
        );
    }

    getErrorMessage(error) {
        return (
            error?.body?.message ||
            error?.message ||
            'An unexpected error occurred.'
        );
    }
}