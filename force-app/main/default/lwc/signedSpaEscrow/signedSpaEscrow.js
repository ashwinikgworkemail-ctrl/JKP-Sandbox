import { LightningElement, api, track } from 'lwc';
import updateSignedDates from '@salesforce/apex/SignedSpaEscrowController.updateSignedDates';
import getSigningContext from '@salesforce/apex/SignedSpaEscrowController.getSigningContext';
import { notifyRecordUpdateAvailable } from 'lightning/uiRecordApi';
import { ShowToastEvent } from 'lightning/platformShowToastEvent';

export default class SignedSpaEscrow extends LightningElement {
    spaFile;
    spaFileName;
    escrowFile;
    escrowFileName;
    @api recordId;
    @track spaSignedDate;
    @track escrowSignedDate;
    isSaving = false;
    // The escrow section shows only for a booking with an active escrow account (SW 28.5).
    withEscrow = false;
    loaded = false;

    connectedCallback() {
        getSigningContext({ opportunityId: this.recordId })
            .then((ctx) => {
                this.withEscrow = ctx.withEscrow === true;
                this.spaSignedDate = this.spaSignedDate || ctx.spaSignedDate;
                this.escrowSignedDate = this.escrowSignedDate || ctx.escrowSignedDate;
            })
            .catch((error) => this.showToast('Error', this.getErrorMessage(error), 'error'))
            .finally(() => {
                this.loaded = true;
            });
    }
    
    get busy() {
        return this.isSaving || !this.loaded;
    }
    get completeDisabled() {
        return this.isSaving || !this.loaded;
    }
    handleSpaDateChange(event) {
        this.spaSignedDate = event.target.value;
    }
    handleEscrowDateChange(event) {
        this.escrowSignedDate = event.target.value;
    }
    handleSpaUpload() {
        const fileInput = this.template.querySelector('.spa-file-input');
        if (fileInput) {
            fileInput.click();
        }
    }
    handleEscrowUpload() {
        const fileInput = this.template.querySelector('.escrow-file-input' );
        if (fileInput) {
            fileInput.click();
        }
    }
    handleSpaFileSelected(event) {
        const file = event.target.files[0];
        if (!file) {
            return;
        }
        this.spaFile = file;
        this.spaFileName = file.name;
        console.log('SPA file selected:', file.name);
    }
    handleEscrowFileSelected(event) {
        const file = event.target.files[0];
        if (!file) {
            return;
        }
        this.escrowFile = file;
        this.escrowFileName = file.name;
        console.log('Escrow file selected:', file.name);
    }
    removeSpaFile() {
        this.spaFile = null;
        this.spaFileName = null;
        const input = this.template.querySelector('.spa-file-input');
        if (input) {
            input.value = '';
        }
    }
    removeEscrowFile() {
        this.escrowFile = null;
        this.escrowFileName = null;
        const input = this.template.querySelector('.escrow-file-input');
        if (input) {
            input.value = '';
        }
    }
    async handleComplete() {
        if (!this.spaSignedDate) {
            this.showToast('Missing Date', 'Please enter the SPA Signed Date.', 'error');
            return;
        }
        if (this.withEscrow && !this.escrowSignedDate) {
            this.showToast('Missing Date', 'Please enter the Escrow Signed Date: this booking has an escrow account.', 'error');
            return;
        }
        this.isSaving = true;
        try {
            await updateSignedDates({
                opportunityId: this.recordId,
                spaSignedDate: this.spaSignedDate,
                escrowSignedDate: this.withEscrow ? this.escrowSignedDate : null
            });

            this.showToast('Success', 'SPA signing recorded. The booking has moved to Tranche Payment.', 'success');
            await notifyRecordUpdateAvailable([{ recordId: this.recordId }]);

            this.dispatchEvent(
                new CustomEvent('completed', {
                    detail: {
                        spaSignedDate: this.spaSignedDate,
                        escrowSignedDate: this.escrowSignedDate
                    }
                })
            );
            this.dispatchEvent(new CustomEvent('close'));
        } catch (error) {
            console.error( 'Error updating SPA / Escrow:',  error);
            this.showToast('Error',this.getErrorMessage(error),'error' );
        } finally {
            this.isSaving = false;
        }
    }
    handleCancel() {
        this.dispatchEvent(new CustomEvent('close'));
    }
    getErrorMessage(error) {
        return error?.body?.message ||
            error?.message ||
            'Something went wrong.';
    }
    showToast(title, message, variant) {
        this.dispatchEvent(
            new ShowToastEvent({
                title,
                message,
                variant
            })
        );
    }
}