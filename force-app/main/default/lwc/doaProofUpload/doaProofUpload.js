import { LightningElement, api } from 'lwc';
import { ShowToastEvent } from 'lightning/platformShowToastEvent';
import { CloseActionScreenEvent } from 'lightning/actions';
import { notifyRecordUpdateAvailable } from 'lightning/uiRecordApi';
import LOGO_WHITE from '@salesforce/resourceUrl/Logo_White';
import updateTask from '@salesforce/apex/DoaProofUploadController.updateTask';

export default class DoaProofUpload extends LightningElement {
    @api recordId; // Receives Task ID or Case ID
    logoWhite = LOGO_WHITE;
    pageTitle = 'Upload Payment Proof Communication';

    get acceptedFormats() {
        return ['.pdf', '.png', '.jpg', '.jpeg'];
    }

    // Runs automatically when document finishes uploading
    async handleUploadFinished(event) {
        const uploadedFiles = event.detail.files;
        if (!uploadedFiles || uploadedFiles.length === 0) {
            return;
        }

        try {
            // 1. Call Apex to complete the task and trigger approval
            await updateTask({ recordId: this.recordId });

            // 2. Show Success Toast
            this.dispatchEvent(
                new ShowToastEvent({
                    title: 'Success!',
                    message: 'Payment proof uploaded and Task completed. Submitted for Financial Approval.',
                    variant: 'success'
                })
            );

            // 3. Refresh UI record data
            try {
                await notifyRecordUpdateAvailable([{ recordId: this.recordId }]);
            } catch (refreshErr) {
                console.warn('UI refresh note:', refreshErr);
            }

            // 4. Automatically close the modal
            this.closeModal();

        } catch (error) {
            console.error('Error updating task:', error);
            this.dispatchEvent(
                new ShowToastEvent({
                    title: 'Error updating task',
                    message: error?.body?.message || error?.message || 'Unknown error occurred.',
                    variant: 'error'
                })
            );
        }
    }

    // Closes modal on Cancel click
    handleCancel() {
        this.closeModal();
    }

    // Universal closer: handles Quick Actions, Aura wrapper, and custom container modals
    closeModal() {
        // Standard Salesforce Action closer
        this.dispatchEvent(new CloseActionScreenEvent());
        
        // Custom parent container closer events (matches what the 'X' button does)
        this.dispatchEvent(new CustomEvent('close', { bubbles: true, composed: true }));
        this.dispatchEvent(new CustomEvent('cancel', { bubbles: true, composed: true }));
    }
}