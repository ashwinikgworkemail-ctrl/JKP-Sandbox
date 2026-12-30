import { LightningElement, api,wire } from 'lwc';
import { CloseActionScreenEvent } from 'lightning/actions';
import { ShowToastEvent } from 'lightning/platformShowToastEvent';
import generateFirstReminderLetter from '@salesforce/apex/DocGenController.generateFirstReminderLetter';
import { CurrentPageReference } from 'lightning/navigation';
import getStatus from '@salesforce/apex/DocGenController.getStatus';
import getPreviewUrl from '@salesforce/apex/DocGenController.getPreviewUrl';
import sendToCustomer from '@salesforce/apex/DocGenController.sendToCustomer';
import deleteGeneratedFiles from '@salesforce/apex/DocGenController.deleteGeneratedFiles';
import { RefreshEvent } from 'lightning/refresh';

const POLL_INTERVAL_MS = 3000;
const MAX_POLL_ATTEMPTS = 40;

export default class Tranche1stRemainderLetter extends LightningElement {
   @api configKey = 'Tranche_Call_1_Reminder';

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
    paymentScheduleId;
    interestSelectionJson;
    pageRefReady = false;

    @api
    get recordId() {
        return this._recordId;
    }

    @wire(CurrentPageReference)
    getPageReference(pageRef) {
        if (!pageRef) {
            return;
        }

        console.log(
            'First Reminder Page Reference:',
            JSON.stringify(pageRef)
        );

        console.log(
            'First Reminder State:',
            JSON.stringify(pageRef.state)
        );

        this.paymentScheduleId =
            pageRef.state?.c__paymentScheduleId || null;

        this.interestSelectionJson =
            pageRef.state?.c__interestSelection || '{}';

        this.pageRefReady = true;

        console.log('Generation Parameters:', {
            recordId: this._recordId,
            paymentScheduleId: this.paymentScheduleId,
            interestSelectionJson: this.interestSelectionJson
        });

        this.tryStart();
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
        if (
            !this._recordId ||
            !this.isConnected ||
            !this.pageRefReady ||
            this.hasStarted
        ) {
            return;
        }

        if (!this.paymentScheduleId) {
            this.showError(
                'Payment Schedule ID was not received. Please close this window and try again.'
            );
            this.hasStarted = true;
            return;
        }

        this.hasStarted = true;
        this.startGeneration();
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

        this.loadingMessage = 'Generating First Reminder Letter...';

        try {
           const result = await generateFirstReminderLetter({
                recordId: this._recordId,
                interestSelectionJson: this.interestSelectionJson || '{}',
                paymentScheduleId: this.paymentScheduleId
            });

            if (!this.isConnected) return;

            if (
                !result ||
                !result.isSuccess ||
                !result.dgpId
            ) {
                throw new Error(
                    result?.errorMessage ||
                    'Unable to start First Reminder document generation.'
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

    // STEP 2: Check document generation status
    async checkGenerationStatus() {

        if (!this.isConnected || !this.dgpId) return;

        try {

            this.loadingMessage =
                'Waiting for First Reminder document generation...';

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
                    'First Reminder document generation failed. ' +
                    (res.message || 'Check the DGP record.')
                );
            }

            this.pollCount++;

            if (this.pollCount >= MAX_POLL_ATTEMPTS) {

                throw new Error(
                    'Document generation timed out. Please check the DGP record.'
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

    // STEP 3: Load PDF preview
    async loadPreview() {

        this.loadingMessage = 'Loading First Reminder PDF preview...';

        const url = await getPreviewUrl({
            recordId: this._recordId,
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

    // STEP 4: Send First Reminder to Customer
    async handleSendToCustomer() {

        if (!this._recordId) {
            this.showError('Record ID is missing.');
            return;
        }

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
                recordId: this._recordId,
                configKey: this.configKey,
                dgpId: this.dgpId,
                interestSelectionJson: JSON.stringify({
                    [this.paymentScheduleId]: selection[this.paymentScheduleId] === true
                })
            });

            this.dispatchEvent(
                new ShowToastEvent({
                    title: 'Success',
                    message: 'First Reminder Letter send request completed.',
                    variant: 'success'
                })
            );
         this.dispatchEvent(new RefreshEvent());
        } catch (error) {

            if (this.isConnected) {
                this.showError(this.getErrorMessage(error));
            }

        } finally {

            if (this.isConnected) {
                this.isLoading = false;
            }
        }

        await this.handleCancel();
    }

    // STEP 5: Cancel and clean generated files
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

        if (!dgpId || !this._recordId) return;

        try {

            await deleteGeneratedFiles({
                recordId: this._recordId,
                dgpId
            });

        } catch (error) {
            // Cleanup failure should not prevent closing the action.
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

        this.dispatchEvent(
            new ShowToastEvent({
                title: 'Document Generation Error',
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