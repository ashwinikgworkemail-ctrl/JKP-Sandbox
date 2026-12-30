import { LightningElement, api } from 'lwc';

import { CloseActionScreenEvent } from 'lightning/actions';
import { ShowToastEvent } from 'lightning/platformShowToastEvent';
import generateDocument  from '@salesforce/apex/DocGenController.generateDocument';
import getDGPStatus from '@salesforce/apex/DocGenController.getStatus';
import getGeneratedPdfPreviewUrl from '@salesforce/apex/DocGenController.getPreviewUrl';
import sendToCustomer  from '@salesforce/apex/DocGenController.sendToCustomer';
import deleteGeneratedFiles from '@salesforce/apex/DocGenController.deleteGeneratedFiles';
import completeTask from '@salesforce/apex/DocGenController.completeTask';

const POLL_INTERVAL_MS = 3000;
const MAX_POLL_ATTEMPTS = 40;

const CONFIG_KEY = 'Vacant_Possession_Letter';

export default class VplLetter extends LightningElement {

    _recordId;
    _isComponentConnected = false;

    hasStarted = false;
    isLoading = false;
    hasPreview = false;

    errorMessage;
    pdfUrl;

    dgpId;
    pollCount = 0;
    pollTimer;

    loadingMessage = 'Preparing Vacant Possession Letter...';


    @api
    get recordId() {
        return this._recordId;
    }

    set recordId(value) {
        this._recordId = value;
        if ( value && this._isComponentConnected &&  !this.hasStarted ) {
            this.hasStarted = true;
            this.startGeneration();
        }
    }


    connectedCallback() {
        debugger;
        this._isComponentConnected = true;
        if (this._recordId && !this.hasStarted) {
            this.hasStarted = true;
            this.startGeneration();
        }
    }


    disconnectedCallback() {
        this._isComponentConnected = false;
        this.clearTimer();
        this.pdfUrl = undefined;
    }


    get isSendDisabled() {
        return !this.hasPreview || this.isLoading;
    }

    async startGeneration() {
        if (!this._recordId || this.isLoading) {
            return;
        }

        this.clearTimer();
        this.isLoading = true;
        this.hasPreview = false;
        this.pdfUrl = undefined;
        this.errorMessage = undefined;
        this.loadingMessage = 'Generating Vacant Possession Letter...';

        try {
            const result = await generateDocument({
                recordId: this._recordId,
                configKey: CONFIG_KEY
            });

            if (!this._isComponentConnected) {
                return;
            }

            if (!result || !result.isSuccess || !result.dgpId ) {
                throw new Error(result?.errorMessage ||'Unable to generate Vacant Possession Letter.' );
            }

            this.dgpId = result.dgpId;
            this.pollCount = 0;
            await this.checkGenerationStatus();

        } catch (error) {
            console.error('Vacant Possession Letter generation error:', error );
            if (this._isComponentConnected) {
                this.showError(this.getErrorMessage(error));
            }
        }
    }

    async checkGenerationStatus() {
        if (!this._isComponentConnected || !this.dgpId) {
            return;
        }
        try {
            this.loadingMessage ='Waiting for Vacant Possession Letter PDF...';
            const statusResult = await getDGPStatus({
                dgpId: this.dgpId
            });

            if (!this._isComponentConnected) {
                return;
            }
            const status = statusResult?.status;

            if (status === 'Success') {
                await this.loadGeneratedPdf();
                return;
            }

            if (status === 'Failure') {
                throw new Error( statusResult?.message || 'Document generation failed.');
            }

            this.pollCount++;
            if (this.pollCount >= MAX_POLL_ATTEMPTS) {
                throw new Error('Document generation timed out.');
            }

            this.pollTimer = setTimeout(() => {
                this.pollTimer = undefined;
                this.checkGenerationStatus();

            }, POLL_INTERVAL_MS);

        } catch (error) {
            console.error('Document status error:', error);
            if (this._isComponentConnected) {
                this.showError(this.getErrorMessage(error));
            }
        }
    }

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
            throw new Error('PDF preview URL was not returned.' );
        }

        this.pdfUrl = previewUrl;
        this.hasPreview = true;
        this.isLoading = false;

        this.clearTimer();
    }

    // async handleSendToCustomer() {
    //     if (!this._recordId || !this.hasPreview) {
    //         this.showError('Please wait until the PDF preview is ready.' );
    //         return;
    //     }
    //     this.isLoading = true;

    //     try {
    //         await sendToCustomer({
    //             recordId: this._recordId,
    //             configKey: CONFIG_KEY,
    //             dgpId: this.dgpId
    //         });
    //         if (!this._isComponentConnected) {
    //             return;
    //         }
    //          try {
    //             await completeTask({ caseId: this.recordId, taskId: this.taskId, configKey: CONFIG_KEY });
    //         } catch (error) {
    //             if (this.isConnected) {
    //                 this.showError('Document was sent, but the task could not be marked Completed: '
    //                     + this.getErrorMessage(error));
    //             }
    //             return;
    //         }
    //         this.dispatchEvent(
    //             new ShowToastEvent({
    //                 title: 'Success',
    //                 message:
    //                     'Vacant Possession Letter sent successfully.',
    //                 variant: 'success'
    //             })
    //         );
    //          await this.handleCancel();
    //     } catch (error) {
    //         this.showError( this.getErrorMessage(error) );
    //     } finally {
    //         if (this._isComponentConnected) {
    //             this.isLoading = false;
    //         }
    //     }
    // }

    async handleSendToCustomer() {
        if (!this._recordId || !this.hasPreview) {
            this.showError('Please wait until the PDF preview is ready.');
            return;
        }
        this.isLoading = true;

        try {
            await sendToCustomer({
                recordId: this._recordId,
                configKey: CONFIG_KEY,
                dgpId: this.dgpId
            });
        } catch (error) {
            this.isLoading = false;
            this.showError(this.getErrorMessage(error));
            return;
        }

        // The letter is sent and stored, so a task failure must not stop the cleanup
        let taskError;
        try {
            await completeTask({ caseId: this._recordId, taskId: this.taskId, configKey: CONFIG_KEY });
        } catch (error) {
            taskError = this.getErrorMessage(error);
        }

        this.dispatchEvent(
            new ShowToastEvent({
                title: taskError ? 'Letter sent, task not completed' : 'Success',
                message: taskError || 'Vacant Possession Letter sent successfully.',
                variant: taskError ? 'warning' : 'success',
                mode: taskError ? 'sticky' : 'dismissible'
            })
        );
        await this.handleCancel();
    }

    async handleCancel() {
        this.clearTimer();
        const dgpId = this.dgpId;
        this.dgpId = undefined;
        await this.removeGeneratedFiles(dgpId);
        this.dispatchEvent(new CloseActionScreenEvent());
        this.dispatchEvent(new CustomEvent('close', { bubbles: true, composed: true }));
    }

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
        this.dispatchEvent(
            new ShowToastEvent({
                title: 'Vacant Possession Letter Error',
                message,
                variant: 'error',
                mode: 'sticky'
            })
        );
    }

    getErrorMessage(error) {
        return ( error?.body?.message ||  error?.message || 'An unexpected error occurred.');
    }
}