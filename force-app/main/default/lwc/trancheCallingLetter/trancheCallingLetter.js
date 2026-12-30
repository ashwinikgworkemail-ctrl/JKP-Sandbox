import { LightningElement, api, wire } from 'lwc';
import { CurrentPageReference } from 'lightning/navigation';
import { CloseActionScreenEvent } from 'lightning/actions';
import { ShowToastEvent } from 'lightning/platformShowToastEvent';
import { publish, MessageContext } from 'lightning/messageService';
import { RefreshEvent } from 'lightning/refresh';
import generateTrancheLetter from '@salesforce/apex/DocGenController.generateTrancheLetter';
//import generateDocument from '@salesforce/apex/DocGenController.generateDocument';
import getDGPStatus  from '@salesforce/apex/DocGenController.getStatus';
import getGeneratedPdfPreviewUrl  from '@salesforce/apex/DocGenController.getPreviewUrl';
import sendToCustomer from '@salesforce/apex/DocGenController.sendToCustomer';
import deleteGeneratedFiles from '@salesforce/apex/DocGenController.deleteGeneratedFiles';
import PAYMENT_SCHEDULE_REFRESH_CHANNEL from '@salesforce/messageChannel/PaymentScheduleRefresh__c';
const POLL_INTERVAL_MS = 3000;
const MAX_POLL_ATTEMPTS = 40;

const CONFIG_KEY = 'Tranche_Calling_Letter';

export default class TrancheCallingLetter extends LightningElement {

    @wire(MessageContext)
    messageContext;

    _recordId;
    _isComponentConnected = false;

    hasStarted = false;
    isLoading = false;
    hasPreview = false;

    errorMessage;
    loadingMessage = 'Preparing Tranche Payment Demand Letter...';

    dgpId;
    pollCount = 0;
    pollTimer;
    pdfUrl;
    
    pageRefReady = false;
    @api
    get recordId() {
        return this._recordId;
    }

    set recordId(value) {
        this._recordId = value;
            this.tryStart(); //added
    

        // if (
        //     value &&
        //     this._isComponentConnected &&
        //     !this.hasStarted
        // ) {
        //     this.hasStarted = true;
        //     this.startGeneration();
        // }
    }

    connectedCallback() {
        this._isComponentConnected = true;
            this.tryStart();

        // if (this._recordId && !this.hasStarted) {
        //     this.hasStarted = true;
        //     this.startGeneration();
        // }
    }

    disconnectedCallback() {
        this._isComponentConnected = false;
        this.clearTimer();
        this.pdfUrl = undefined;
    }
    interestSelection = {};
    paymentScheduleId;
    @wire(CurrentPageReference)
    getPageReference(pageRef) {
        if (!pageRef || this.hasStarted) return;

        const selection = pageRef.state?.c__interestSelection;
        this.paymentScheduleId = pageRef.state?.c__paymentScheduleId || null;
        try {
            this.interestSelection = selection ? JSON.parse(selection) : {};
        } catch (error) {
            this.interestSelection = {};
        }
        this.pageRefReady = true;
        this.tryStart();
    }

    tryStart() {
        if (this._recordId && this._isComponentConnected && this.pageRefReady && !this.hasStarted) {
            this.hasStarted = true;
            this.startGeneration();
        }
    }

    get isSendDisabled() {
        return !this.hasPreview || this.isLoading;
    }

    // Generate Tranche Payment Demand Letter
    async startGeneration() {

        if (!this._recordId || this.isLoading) {
            return;
        }

        this.clearTimer();

        this.isLoading = true;
        this.hasPreview = false;
        this.pdfUrl = undefined;
        this.errorMessage = undefined;

        this.loadingMessage =
            'Generating Tranche Payment Demand Letter...';

        try {
            const result = await generateTrancheLetter({
                recordId: this._recordId,
                interestSelectionJson: JSON.stringify(this.interestSelection),
                paymentScheduleId: this.paymentScheduleId
            });
            if (!this._isComponentConnected) {
                return;
            }

            if (!result || !result.isSuccess || !result.dgpId) {
                throw new Error(
                    result?.errorMessage ||
                    'Unable to generate Tranche Payment Demand Letter.'
                );
            }

            this.dgpId = result.dgpId;
            this.pollCount = 0;

            await this.checkGenerationStatus();

        } catch (error) {

            console.error(
                'Tranche Demand Letter generation error:',
                error
            );

            if (this._isComponentConnected) {
                this.showError(this.getErrorMessage(error));
            }
        }
    }

    // Check DGP generation status
    async checkGenerationStatus() {

        if (!this._isComponentConnected || !this.dgpId) {
            return;
        }

        try {

            this.loadingMessage =
                'Waiting for Tranche Payment Demand Letter PDF...';

            const statusResult = await getDGPStatus({
                dgpId: this.dgpId
            });

            if (!this._isComponentConnected) {
                return;
            }

            const status = statusResult?.status;

            console.log(
                'Tranche Demand Letter DGP Status:',
                statusResult
            );

            if (status === 'Success') {
                await this.loadGeneratedPdf();
                return;
            }

            if (status === 'Failure') {
                throw new Error(
                    statusResult?.message ||
                    'Tranche Payment Demand Letter generation failed.'
                );
            }

            this.pollCount++;

            if (this.pollCount >= MAX_POLL_ATTEMPTS) {
                throw new Error(
                    'Document generation timed out.'
                );
            }

            this.pollTimer = setTimeout(() => {
                this.pollTimer = undefined;
                this.checkGenerationStatus();
            }, POLL_INTERVAL_MS);

        } catch (error) {

            console.error(
                'Tranche Demand Letter status error:',
                error
            );

            if (this._isComponentConnected) {
                this.showError(this.getErrorMessage(error));
            }
        }
    }

    // Load generated PDF preview
    async loadGeneratedPdf() {

        this.loadingMessage = 'Loading PDF preview...';

        const previewUrl = await getGeneratedPdfPreviewUrl({
            recordId: this._recordId,
            dgpId: this.dgpId
        });

        if (!this._isComponentConnected) {
            return;
        }

        if (!previewUrl) {
            throw new Error(
                'PDF preview URL was not returned.'
            );
        }

        this.pdfUrl = previewUrl;
        this.hasPreview = true;
        this.isLoading = false;

        this.clearTimer();
    }

    // Send Tranche Payment Demand Letter to Customer
    async handleSendToCustomer() {

        if (!this._recordId || !this.hasPreview) {
            this.showError( 'Please wait until the PDF preview is ready.' );
            return;
        }

        this.isLoading = true;

        try {

            await sendToCustomer({
                recordId: this._recordId,
                configKey: CONFIG_KEY,
                dgpId: this.dgpId,
                interestSelectionJson: JSON.stringify(this.interestSelection)
            });

            if (!this._isComponentConnected) {
                return;
            }

            publish(this.messageContext, PAYMENT_SCHEDULE_REFRESH_CHANNEL, {
                refreshToken: `${Date.now()}`
            });
            this.dispatchEvent(new RefreshEvent());
            window.dispatchEvent(new CustomEvent('paymentschedulerefresh'));

            this.dispatchEvent(
                new ShowToastEvent({
                    title: 'Success',
                    message: 'Tranche Payment Demand Letter sent successfully.',
                    variant: 'success'
                })
            );
             await this.handleCancel();
        } catch (error) {

            this.showError(
                this.getErrorMessage(error)
            );

        } finally {

            if (this._isComponentConnected) {
                this.isLoading = false;
            }
        }
    }
    

    // Cancel action
    async handleCancel() {

        this.clearTimer();
         const dgpId = this.dgpId;
        this.dgpId = undefined;
        await this.removeGeneratedFiles(dgpId);
        this.dispatchEvent(
            new CloseActionScreenEvent()
        );
    }
    async removeGeneratedFiles(dgpId) {
        if (!dgpId || !this.recordId) return;
        try {
            await deleteGeneratedFiles({ recordId: this.recordId, dgpId });
        } catch (error) {
            this.clearTimer();
        }
    }
    // Clear polling timer
    clearTimer() {

        if (this.pollTimer) {
            clearTimeout(this.pollTimer);
            this.pollTimer = undefined;
        }
    }

    // Display errors
    showError(message) {

        this.clearTimer();

        this.isLoading = false;
        this.errorMessage = message;

        this.dispatchEvent(
            new ShowToastEvent({
                title: 'Tranche Payment Demand Letter Error',
                message,
                variant: 'error',
                mode: 'sticky'
            })
        );
    }

    // Get error message
    getErrorMessage(error) {

        return (
            error?.body?.message ||
            error?.message ||
            'An unexpected error occurred.'
        );
    }
}