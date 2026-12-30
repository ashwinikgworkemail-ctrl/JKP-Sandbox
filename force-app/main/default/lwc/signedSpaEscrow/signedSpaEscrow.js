import { LightningElement, api, track } from 'lwc';
import updateSignedDates from '@salesforce/apex/SignedSpaEscrowController.updateSignedDates';
import getSigningContext from '@salesforce/apex/SignedSpaEscrowController.getSigningContext';
import { notifyRecordUpdateAvailable } from 'lightning/uiRecordApi';
import { ShowToastEvent } from 'lightning/platformShowToastEvent';
import { uploadFileToFolder, loadMaxFileSize, sizeLabel } from 'c/sharePointUploader';

const EXTENSIONS = ['pdf', 'jpg', 'jpeg', 'png'];

export default class SignedSpaEscrow extends LightningElement {
    spaFile;
    spaFileName;
    @api recordId;
    @track spaSignedDate;
    isSaving = false;
    loaded = false;
    // The booking's Property Documents folder, the name the file is given there, and the one already saved.
    folderId;
    savedName = 'Signed SPA';
    signedFile;
    progress = 0;

    connectedCallback() {
        getSigningContext({ opportunityId: this.recordId })
            .then((ctx) => {
                this.spaSignedDate = this.spaSignedDate || ctx.spaSignedDate;
                this.folderId = ctx.folderId;
                this.savedName = ctx.fileName;
                this.signedFile = ctx.signedFile;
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
    get uploading() {
        return this.isSaving && !!this.spaFile;
    }
    get uploadLabel() {
        return this.signedFile || this.spaFile ? 'Choose another file' : 'Choose file';
    }
    get showSignedFile() {
        return !!this.signedFile && !this.spaFile;
    }
    handleSpaDateChange(event) {
        this.spaSignedDate = event.target.value;
    }
    handleSpaUpload() {
        const fileInput = this.template.querySelector('.spa-file-input');
        if (fileInput) {
            fileInput.click();
        }
    }
    handleSpaFileSelected(event) {
        const file = event.target.files[0];
        if (!file) {
            return;
        }
        if (!EXTENSIONS.includes(this.extensionOf(file))) {
            event.target.value = '';
            this.showToast('Wrong file type', 'The signed SPA must be a PDF, JPG, JPEG or PNG file.', 'error');
            return;
        }
        this.spaFile = file;
        this.spaFileName = file.name;
    }
    removeSpaFile() {
        this.spaFile = null;
        this.spaFileName = null;
        const input = this.template.querySelector('.spa-file-input');
        if (input) {
            input.value = '';
        }
    }
    async handleComplete() {
        if (!this.spaSignedDate) {
            this.showToast('Missing Date', 'Please enter the SPA Signed Date.', 'error');
            return;
        }
        // Checked before the upload, so a refused date leaves no file behind.
        if (this.spaSignedDate > new Date().toLocaleDateString('en-CA')) {
            this.showToast('Check the date', 'The SPA Signed Date cannot be in the future.', 'error');
            return;
        }
        if (!this.spaFile && !this.signedFile) {
            this.showToast('Missing File', 'Please choose the signed SPA to upload.', 'error');
            return;
        }
        this.isSaving = true;
        try {
            if (this.spaFile) {
                await this.uploadSignedSpa();
            }
            await updateSignedDates({
                opportunityId: this.recordId,
                spaSignedDate: this.spaSignedDate
            });

            this.showToast('Success', 'SPA signing recorded. The booking has moved to Tranche Payment.', 'success');
            await notifyRecordUpdateAvailable([{ recordId: this.recordId }]);

            this.dispatchEvent(
                new CustomEvent('completed', {
                    detail: {
                        spaSignedDate: this.spaSignedDate
                    }
                })
            );
            this.dispatchEvent(new CustomEvent('close'));
        } catch (error) {
            console.error( 'Error updating the SPA signing:',  error);
            this.showToast('Error',this.getErrorMessage(error),'error' );
        } finally {
            this.isSaving = false;
        }
    }
    /** Saves the file in the booking's Property Documents as "Signed SPA". Kept if the next step fails, so it is not sent twice. */
    async uploadSignedSpa() {
        if (!this.folderId) {
            throw new Error('The Property Documents folder of this booking is not ready in SharePoint yet, so the signed SPA cannot be saved.');
        }
        const maxBytes = await loadMaxFileSize();
        if (this.spaFile.size > maxBytes) {
            throw new Error(`The signed SPA must be ${sizeLabel(maxBytes)} or smaller.`);
        }
        const name = `${this.savedName}.${this.extensionOf(this.spaFile)}`;
        this.progress = 0;
        const saved = await uploadFileToFolder({
            documentId: this.folderId,
            file: new File([this.spaFile], name, { type: this.spaFile.type }),
            onProgress: (percent) => {
                this.progress = percent;
            }
        });
        this.signedFile = saved.storedName || name;
        this.removeSpaFile();
    }
    extensionOf(file) {
        return file.name.includes('.') ? file.name.split('.').pop().toLowerCase() : '';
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