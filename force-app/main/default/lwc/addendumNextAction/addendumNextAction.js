import { LightningElement, api, track } from 'lwc';
import { ShowToastEvent } from 'lightning/platformShowToastEvent';
import { CloseActionScreenEvent } from 'lightning/actions';
import { notifyRecordUpdateAvailable } from 'lightning/uiRecordApi';
import { RefreshEvent } from 'lightning/refresh';
import LOGO_WHITE from '@salesforce/resourceUrl/Logo_White';
import { uploadFileToFolder } from 'c/sharePointUploader';

import load from '@salesforce/apex/AddendumCoPurchaserController.load';
import refreshFolders from '@salesforce/apex/AddendumCoPurchaserController.refreshFolders';
import saveDetails from '@salesforce/apex/AddendumCoPurchaserController.saveDetails';
import saveAndCloseVerifyTask from '@salesforce/apex/AddendumCoPurchaserController.saveAndCloseVerifyTask';
import confirmAddendum from '@salesforce/apex/AddendumCoPurchaserController.confirmAddendum';
import recordSigning from '@salesforce/apex/AddendumCoPurchaserController.recordSigning';
import getCountryOptions from '@salesforce/apex/AddendumCoPurchaserController.getCountryOptions';
import getStateOptions from '@salesforce/apex/AddendumCoPurchaserController.getStateOptions';

const VERIFY = 'Verify & Upload Co-purchaser Documents';
const CONFIRM = 'Confirm Addendum';
const SIGNING = 'Addendum Signing';

// The folders this lane's own steps fill, as opposed to the papers the customer brings.
const OUTPUT_FOLDERS = {
    [CONFIRM]: 'Confirmed Addendum',
    [SIGNING]: 'Signed Addendum'
};

/**
 * The one Next Action screen of the co-purchaser addendum.
 *
 * All three tasks open it, and it shows the panel for whichever step the ticket is waiting on -
 * CS capturing the co-purchaser, Legal confirming the addendum, or CS recording the signing. The
 * Next Action wrapper hands it the CASE, so the open task is what tells the three apart.
 */
export default class AddendumNextAction extends LightningElement {
    @api recordId;
    logoWhite = LOGO_WHITE;

    @track view;
    @track form = {};
    @track countryOptions = [];
    @track stateOptions = [];
    @track communicationStateOptions = [];
    remarks = '';
    clmDgpId = null;

    isLoading = false;
    isSaving = false;
    uploading = false;
    uploadingName = '';
    uploadPercent = 0;

    connectedCallback() {
        if (this.recordId) {
            this.loadEverything();
        }
    }

    async loadEverything() {
        this.isLoading = true;
        try {
            const [view, countries] = await Promise.all([
                load({ recordId: this.recordId }),
                getCountryOptions()
            ]);
            this.countryOptions = countries || [];
            this.view = view;
            this.form = {
                salutation: view.salutation || '',
                firstName: view.firstName || '',
                lastName: view.lastName || '',
                phone: view.phone || '',
                email: view.email || '',
                nic: view.nic || '',
                street: view.street || '',
                city: view.city || '',
                stateCode: view.stateCode || '',
                postalCode: view.postalCode || '',
                countryCode: view.countryCode || '',
                sameAddress: view.sameAddress !== false,
                cStreet: view.cStreet || '',
                cCity: view.cCity || '',
                cStateCode: view.cStateCode || '',
                cPostalCode: view.cPostalCode || '',
                cCountryCode: view.cCountryCode || '',
                passportExpired: view.passportExpired === true,
                dualCitizen: view.dualCitizen === true,
                powerOfAttorney: view.powerOfAttorney === true,
                signingDate: view.signingDate || this.today,
                uploadDate: view.uploadDate || this.today
            };
            // A state list has to be in place before its value, or the combobox shows an empty box
            if (this.form.countryCode) {
                this.stateOptions = (await getStateOptions({ countryCode: this.form.countryCode })) || [];
            }
            if (this.form.cCountryCode) {
                this.communicationStateOptions =
                    (await getStateOptions({ countryCode: this.form.cCountryCode })) || [];
            }
        } catch (error) {
            this.showToast('This screen could not be loaded', this.messageOf(error), 'error');
        } finally {
            this.isLoading = false;
        }
    }

    get today() {
        return new Date().toISOString().slice(0, 10);
    }

    // ------------------------------------------------------------------ which step is showing
    get hasStep() {
        return !!this.view && !!this.view.openStep;
    }
    get isVerifyStep() {
        return this.hasStep && this.view.openStep === VERIFY;
    }
    get isConfirmStep() {
        return this.hasStep && this.view.openStep === CONFIRM;
    }
    get isSigningStep() {
        return this.hasStep && this.view.openStep === SIGNING;
    }
    get nothingToDo() {
        return !!this.view && !this.view.openStep;
    }
    get nothingToDoMessage() {
        if (this.view && this.view.isCoPurchaserLane === false) {
            return 'This ticket is not an Addendum for adding a co-purchaser, so this screen has '
                + 'nothing to do on it. Set the Sub Type to "adding a co-purchaser" if that is '
                + 'what it is.';
        }
        return 'There is no open task on this ticket for the co-purchaser addendum. Either every '
            + 'step is done, or the ticket is waiting on somebody else. Open the ticket to see '
            + 'where it has got to.';
    }

    get pageTitle() {
        if (this.isVerifyStep) return 'Verify the Co-purchaser (Addendum)';
        if (this.isConfirmStep) return 'Confirm the Addendum (Legal)';
        if (this.isSigningStep) return 'Addendum Signing';
        return 'Addendum - Adding a Co-purchaser';
    }

    get completeLabel() {
        if (this.isVerifyStep) return 'Save & Complete Task';
        if (this.isConfirmStep) return 'Confirm & Email the Addendum';
        return 'Complete Signing & Close Ticket';
    }

    get isBusy() {
        return this.isSaving || this.uploading || this.isLoading;
    }

    // ------------------------------------------------------------------ CLM addendum (Legal)
    get caseId() {
        return (this.view && this.view.caseId) || this.recordId;
    }
    handleClmReady(event) {
        this.clmDgpId = event.detail.dgpId;
    }
    handleClmCleared() {
        this.clmDgpId = null;
    }
    markClmUsed() {
        const panel = this.template.querySelector('c-case-clm-document');
        if (panel) {
            panel.markUsed();
        }
    }

    // ------------------------------------------------------------------ context strip
    get existingPurchaserLabel() {
        return (this.view && this.view.existingPurchaser) || '--';
    }
    get unitLabel() {
        if (!this.view) return '--';
        return this.view.unitName || this.view.bookingName || '--';
    }
    get coPurchaserLabel() {
        const name = [this.form.firstName, this.form.lastName].filter(Boolean).join(' ').trim();
        return name || 'the co-purchaser';
    }
    get contactLine() {
        return [this.form.phone, this.form.email].filter(Boolean).join(' · ') || '--';
    }
    get permanentAddressLine() {
        const country = this.labelFor(this.countryOptions, this.form.countryCode);
        const state = this.labelFor(this.stateOptions, this.form.stateCode);
        return [this.form.street, this.form.city, state, this.form.postalCode, country]
            .filter(Boolean).join(', ') || '--';
    }
    get complianceLabel() {
        return (this.view && this.view.complianceOutcome) || 'Not recorded yet';
    }

    labelFor(options, value) {
        if (!value) return '';
        const hit = (options || []).find((option) => option.value === value);
        return hit ? hit.label : value;
    }

    // ------------------------------------------------------------------ addresses
    /** While "same as permanent" is ticked the communication boxes SHOW the permanent values. */
    get communication() {
        if (this.form.sameAddress) {
            return {
                street: this.form.street,
                city: this.form.city,
                stateCode: this.form.stateCode,
                postalCode: this.form.postalCode,
                countryCode: this.form.countryCode
            };
        }
        return {
            street: this.form.cStreet,
            city: this.form.cCity,
            stateCode: this.form.cStateCode,
            postalCode: this.form.cPostalCode,
            countryCode: this.form.cCountryCode
        };
    }

    get isStateDisabled() {
        return !this.form.countryCode;
    }
    get statePlaceholder() {
        return this.form.countryCode ? 'Select State / District' : 'Select a country first';
    }
    get isCommunicationStateDisabled() {
        return this.form.sameAddress || !this.form.cCountryCode;
    }

    /**
     * Every box on this step is required (13 November). State is the one exception, and only where
     * the country genuinely has no districts to offer - 55 of the 242 countries in this org's list
     * have none, so demanding one of those would make the form impossible to finish.
     */
    get isStateRequired() {
        return this.stateOptions.length > 0;
    }

    // Nothing is asked of the communication address while it is a copy of the permanent one.
    get isCommunicationRequired() {
        return !this.form.sameAddress;
    }

    get isCommunicationStateRequired() {
        return !this.form.sameAddress && this.communicationStateOptions.length > 0;
    }
    get communicationStatePlaceholder() {
        return this.form.cCountryCode ? 'Select State / District' : 'Select a country first';
    }

    // ------------------------------------------------------------------ folders
    get allFolders() {
        return (this.view && this.view.folders) || [];
    }

    /** The papers the customer brings, which is every folder bar the two the flow fills itself. */
    get checklistFolders() {
        const mine = Object.values(OUTPUT_FOLDERS);
        return this.allFolders
            .filter((folder) => !mine.includes(folder.name))
            .map((folder) => this.decorate(folder));
    }

    /** The one folder this step has to fill: the confirmed addendum, or the signed one. */
    get outputFolders() {
        const wanted = OUTPUT_FOLDERS[this.view ? this.view.openStep : ''];
        return this.allFolders
            .filter((folder) => folder.name === wanted)
            .map((folder) => this.decorate(folder, true));
    }

    decorate(folder, alwaysRequired = false) {
        const required = alwaysRequired || folder.mandatory;
        return {
            ...folder,
            rowClass: folder.hasFile ? 'folder folder_in' : 'folder',
            icon: folder.hasFile ? 'utility:check' : 'utility:upload',
            iconVariant: folder.hasFile ? 'success' : 'warning',
            tag: required ? 'Required' : 'If applicable',
            tagClass: required ? 'tag tag_required' : 'tag'
        };
    }

    get hasFolders() {
        return this.checklistFolders.length > 0;
    }

    // ------------------------------------------------------------------ input handlers
    handleText(event) {
        this.form = { ...this.form, [event.target.dataset.field]: event.target.value };
    }
    handleCombo(event) {
        this.form = { ...this.form, [event.target.dataset.field]: event.detail.value };
    }
    handleCheckbox(event) {
        this.form = { ...this.form, [event.target.dataset.field]: event.target.checked };
    }
    handleRemarks(event) {
        this.remarks = event.target.value;
    }

    async handleSameAddress(event) {
        const sameAddress = event.target.checked;
        if (sameAddress) {
            this.form = { ...this.form, sameAddress };
            return;
        }
        // Unticking hands over a copy of the permanent address to edit. Starting from a blank form
        // would make somebody retype an address that is usually nearly the same.
        this.form = {
            ...this.form,
            sameAddress,
            cStreet: this.form.cStreet || this.form.street,
            cCity: this.form.cCity || this.form.city,
            cStateCode: this.form.cStateCode || this.form.stateCode,
            cPostalCode: this.form.cPostalCode || this.form.postalCode,
            cCountryCode: this.form.cCountryCode || this.form.countryCode
        };
        if (this.form.cCountryCode && !this.communicationStateOptions.length) {
            this.communicationStateOptions =
                (await getStateOptions({ countryCode: this.form.cCountryCode })) || [];
        }
    }

    async handleCountry(event) {
        const countryCode = event.detail.value;
        // The state that was chosen belongs to the old country, so it goes with it
        this.form = { ...this.form, countryCode, stateCode: '' };
        this.stateOptions = countryCode ? (await getStateOptions({ countryCode })) || [] : [];
    }

    async handleCommunicationCountry(event) {
        const cCountryCode = event.detail.value;
        this.form = { ...this.form, cCountryCode, cStateCode: '' };
        this.communicationStateOptions = cCountryCode
            ? (await getStateOptions({ countryCode: cCountryCode })) || []
            : [];
    }

    // ------------------------------------------------------------------ uploading
    async handleUpload(event) {
        const input = event.target;
        const documentId = input.dataset.docId;
        const file = input.files && input.files[0];
        if (!file || !documentId) {
            return;
        }
        this.uploading = true;
        this.uploadingName = file.name;
        this.uploadPercent = 0;
        try {
            await uploadFileToFolder({
                documentId,
                file,
                onProgress: (percent) => {
                    this.uploadPercent = Math.round(percent);
                }
            });
            this.view = { ...this.view, folders: await refreshFolders({ recordId: this.recordId }) };
            this.showToast('Uploaded', `${file.name} is in the ${input.label} folder.`, 'success');
        } catch (error) {
            this.showToast('That file did not go up', this.messageOf(error), 'error');
        } finally {
            this.uploading = false;
            this.uploadingName = '';
            try {
                // Clearing it lets the same file be chosen again after a failure. A file input is
                // not always writable, and a failure to reset it is not worth losing the upload over.
                input.value = null;
            } catch (cannotReset) {
                // nothing to do - the next different file still fires change
            }
        }
    }

    // ------------------------------------------------------------------ saving
    get payload() {
        const communication = this.communication;
        return {
            salutation: this.form.salutation,
            firstName: this.form.firstName,
            lastName: this.form.lastName,
            phone: this.form.phone,
            email: this.form.email,
            nic: this.form.nic,
            street: this.form.street,
            city: this.form.city,
            stateCode: this.form.stateCode,
            postalCode: this.form.postalCode,
            countryCode: this.form.countryCode,
            sameAddress: this.form.sameAddress,
            cStreet: communication.street,
            cCity: communication.city,
            cStateCode: communication.stateCode,
            cPostalCode: communication.postalCode,
            cCountryCode: communication.countryCode,
            passportExpired: this.form.passportExpired,
            dualCitizen: this.form.dualCitizen,
            powerOfAttorney: this.form.powerOfAttorney
        };
    }

    async handleSaveOnly() {
        this.isSaving = true;
        try {
            await saveDetails({ recordId: this.recordId, details: this.payload });
            this.view = { ...this.view, folders: await refreshFolders({ recordId: this.recordId }) };
            await this.refreshRecord();
            this.showToast('Saved', 'The co-purchaser details are on the ticket. The task is still open.', 'success');
        } catch (error) {
            this.showToast('Not saved', this.messageOf(error), 'error');
        } finally {
            this.isSaving = false;
        }
    }

    async handleComplete() {
        const missing = this.whatIsMissing();
        if (missing.length) {
            this.showToast('Still to do', missing.join('; ') + '.', 'warning');
            return;
        }
        this.isSaving = true;
        try {
            if (this.isVerifyStep) {
                await saveAndCloseVerifyTask({ recordId: this.recordId, details: this.payload });
                this.showToast('Done',
                    'The co-purchaser is verified. Compliance has been told and the addendum is with Legal.',
                    'success');
            } else if (this.isConfirmStep) {
                await confirmAddendum({ recordId: this.recordId, remarks: this.remarks, dgpId: this.clmDgpId });
                this.markClmUsed();
                this.showToast('Done',
                    'The addendum is confirmed and has been emailed to both parties. Signing is with CS.',
                    'success');
            } else {
                await recordSigning({
                    recordId: this.recordId,
                    signingDate: this.form.signingDate,
                    uploadDate: this.form.uploadDate
                });
                this.showToast('Done',
                    `${this.coPurchaserLabel} is now a joint applicant on the booking and the ticket is closed.`,
                    'success');
            }
            await this.refreshRecord();
            this.dispatchEvent(new RefreshEvent());
            this.handleCancel();
        } catch (error) {
            this.showToast('That step could not be completed', this.messageOf(error), 'error');
        } finally {
            this.isSaving = false;
        }
    }

    /**
     * What the screen can see is missing, said in one go rather than one field per attempt. The
     * task trigger checks the same things again on the save - this is only so nobody has to wait
     * for a round trip to be told their form is half empty.
     */
    whatIsMissing() {
        const missing = [];
        if (this.isVerifyStep) {
            const blanks = this.blankFields();
            if (blanks.length) {
                // Mark the boxes themselves, not just the toast: with a dozen required fields on a
                // scrolling form, a message alone leaves somebody hunting for which one it meant.
                this.markTheBlanks();
                missing.push('Fill in ' + this.andList(blanks));
            }
            const empty = this.checklistFolders.filter((folder) => folder.mandatory && !folder.hasFile);
            if (empty.length) {
                missing.push('Upload ' + this.andList(empty.map((folder) => folder.name)));
            }
        } else if (this.isConfirmStep) {
            if (!this.clmDgpId) {
                missing.push('Generate the addendum and wait for its preview');
            }
        } else if (this.isSigningStep) {
            const empty = this.outputFolders.filter((folder) => !folder.hasFile);
            if (empty.length) {
                missing.push('Upload the ' + empty.map((folder) => folder.name).join(' and the '));
            }
            if (this.isSigningStep) {
                if (!this.form.signingDate) missing.push('Set the Signing Date');
                if (!this.form.uploadDate) missing.push('Set the Upload Date');
                if (this.form.signingDate && this.form.uploadDate
                        && this.form.signingDate > this.form.uploadDate) {
                    missing.push('The Signing Date cannot be later than the Upload Date');
                }
                if (this.form.signingDate > this.today || this.form.uploadDate > this.today) {
                    missing.push('Neither date can be in the future');
                }
            }
        }
        return missing;
    }

    /** Turns each unfilled box red and takes the person to the first of them. */
    markTheBlanks() {
        let first = null;
        this.template
            .querySelectorAll('lightning-input, lightning-textarea, lightning-combobox')
            .forEach((field) => {
                if (typeof field.reportValidity === 'function' && !field.checkValidity()) {
                    field.reportValidity();
                    if (!first) {
                        first = field;
                    }
                }
            });
        if (first && typeof first.focus === 'function') {
            first.focus();
        }
    }

    /**
     * Every box this step insists on, said in one go. It mirrors
     * Case_AddingCoPurchaser.whatIsStillBlank exactly - the server refuses the same blanks a
     * moment later, and the two disagreeing would be worse than either being wrong.
     */
    blankFields() {
        const empty = (value) => !value || !String(value).trim();
        const blanks = [];
        if (empty(this.form.salutation)) blanks.push('the Title');
        if (empty(this.form.firstName)) blanks.push('the First Name');
        if (empty(this.form.lastName)) blanks.push('the Last Name');
        if (empty(this.form.phone)) blanks.push('the Phone No');
        if (empty(this.form.email)) blanks.push('the Email');
        if (empty(this.form.nic)) blanks.push('the NIC');

        const address = (which, street, city, countryCode, stateCode, postalCode, hasDistricts) => {
            if (empty(street)) blanks.push(`${which} Street`);
            if (empty(city)) blanks.push(`${which} City`);
            if (empty(countryCode)) {
                blanks.push(`${which} Country`);
            } else if (empty(stateCode) && hasDistricts) {
                blanks.push(`${which} State / District`);
            }
            if (empty(postalCode)) blanks.push(`${which} Pin Code`);
        };
        address('Permanent Address', this.form.street, this.form.city, this.form.countryCode,
            this.form.stateCode, this.form.postalCode, this.stateOptions.length > 0);
        if (!this.form.sameAddress) {
            address('Communication Address', this.form.cStreet, this.form.cCity,
                this.form.cCountryCode, this.form.cStateCode, this.form.cPostalCode,
                this.communicationStateOptions.length > 0);
        }
        return blanks;
    }

    andList(items) {
        if (items.length < 2) return items[0] || '';
        return items.slice(0, -1).join(', ') + ' and ' + items[items.length - 1];
    }

    async refreshRecord() {
        try {
            const records = [{ recordId: this.recordId }];
            if (this.view && this.view.caseId && this.view.caseId !== this.recordId) {
                records.push({ recordId: this.view.caseId });
            }
            await notifyRecordUpdateAvailable(records);
        } catch (ignored) {
            // The record will catch up on its own refresh; nothing here is worth failing over
        }
    }

    handleCancel() {
        this.dispatchEvent(new CloseActionScreenEvent());
        this.dispatchEvent(new CustomEvent('close', { bubbles: true, composed: true }));
        this.dispatchEvent(new CustomEvent('cancel', { bubbles: true, composed: true }));
    }

    messageOf(error) {
        return error?.body?.message || error?.message || 'Something went wrong.';
    }

    showToast(title, message, variant) {
        // An error has to stay up long enough to read and act on; a success should get out of the way.
        const mode = variant === 'success' ? 'dismissable' : 'sticky';
        this.dispatchEvent(new ShowToastEvent({ title, message, variant, mode }));
    }
}