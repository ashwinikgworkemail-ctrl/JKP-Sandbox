import { LightningElement, api } from 'lwc';
import { CloseActionScreenEvent } from 'lightning/actions';
import { ShowToastEvent } from 'lightning/platformShowToastEvent';
import getState from '@salesforce/apex/OfferLetterIssueController.getState';
import issue from '@salesforce/apex/OfferLetterIssueController.issue';
import getStatus from '@salesforce/apex/DocGenController.getStatus';
import getPreviewUrl from '@salesforce/apex/DocGenController.getPreviewUrl';
import sendToCustomer from '@salesforce/apex/DocGenController.sendToCustomer';
import deleteGeneratedFiles from '@salesforce/apex/DocGenController.deleteGeneratedFiles';
import completeTask from '@salesforce/apex/DocGenController.completeTask';
const POLL_INTERVAL_MS = 3000;
const MAX_POLL_ATTEMPTS = 40;

export default class CallForOffersLetter extends LightningElement {
    @api configKey = 'Call_For_Offers';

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
    /** The offer letter state: issued already, the account, and anything blocking a letter. */
    state;
    alreadyIssued = false;
    @api taskId;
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
            this.loadState();
        }
    }

    get isSendDisabled() { return !this.hasPreview || this.isLoading; }

    get blockers() { return this.state && this.state.blockers ? this.state.blockers : []; }
    get hasBlockers() { return this.blockers.length > 0; }
    get issuedOn() { return this.state && this.state.issuedOn ? this.state.issuedOn : ''; }
    get depositDueDate() { return this.state && this.state.depositDueDate ? this.state.depositDueDate : ''; }
    get accountLabel() { return this.state && this.state.accountLabel ? this.state.accountLabel : 'not mapped'; }
    get costSheetName() { return this.state && this.state.costSheetName ? this.state.costSheetName : ''; }

    /** The offer letter is generated once, for the finalised cost sheet; after that the screen says where it is. */
    async loadState() {
        this.isLoading = true;
        this.loadingMessage = 'Checking the booking...';
        try {
            this.state = await getState({ recordId: this._recordId });
            if (!this.isConnected) return;
            this.isLoading = false;
            if (this.hasBlockers) return;
            // Issued but never sent (closed before Send, or the generation failed): generate it again
            if (this.state.issued && this.state.sent) {
                this.alreadyIssued = true;
                return;
            }
            await this.startGeneration();
        } catch (error) {
            if (this.isConnected) this.showError(this.getErrorMessage(error));
        }
    }

    async startGeneration() {
        this.clearTimer();
        this.isLoading = true;
        this.hasPreview = false;
        this.pdfUrl = undefined;
        this.errorMessage = undefined;
        this.loadingMessage = 'Generating document...';

        try {
            const result = await issue({ recordId: this._recordId });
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
        if (!this.hasPreview) {
            this.showError('Please wait until the document preview is ready.');
            return;
        }
        this.isLoading = true;
        this.errorMessage = undefined;
        try {
            await sendToCustomer({
                recordId: this._recordId,
                configKey: this.configKey,
                dgpId: this.dgpId
            });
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
}