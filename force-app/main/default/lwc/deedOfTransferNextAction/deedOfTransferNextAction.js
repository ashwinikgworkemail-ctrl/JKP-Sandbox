import { LightningElement, api, track } from 'lwc';
import { ShowToastEvent } from 'lightning/platformShowToastEvent';
import { CloseActionScreenEvent } from 'lightning/actions';
import { notifyRecordUpdateAvailable } from 'lightning/uiRecordApi';
import { RefreshEvent } from 'lightning/refresh';
import LOGO_WHITE from '@salesforce/resourceUrl/Logo_White';
import { uploadFileToFolder } from 'c/sharePointUploader';

import load from '@salesforce/apex/DeedOfTransferController.load';
import refreshFolders from '@salesforce/apex/DeedOfTransferController.refreshFolders';
import getFileLink from '@salesforce/apex/DeedOfTransferController.getFileLink';
import completeDocuments from '@salesforce/apex/DeedOfTransferController.completeDocuments';
import legalDecision from '@salesforce/apex/DeedOfTransferController.legalDecision';
import resubmitDraft from '@salesforce/apex/DeedOfTransferController.resubmitDraft';
import confirmPayment from '@salesforce/apex/DeedOfTransferController.confirmPayment';
import recordSigning from '@salesforce/apex/DeedOfTransferController.recordSigning';

const DOCUMENTS = 'DOT Document Confirmation';
const LEGAL = 'Confirm / amend DOT';
const REVISE = 'Revise DOT Draft';
const PAYMENT = 'DOT Outstanding Payment Confirmation';
const SIGNING = 'DOT Signing';

const DOC_REQUEST = 'DOT Request';
const DOC_DRAFT = 'DOT Draft';
const DOC_EXECUTED = 'Executed DOT';

// D-22: an image or a PDF. The file picker offers only these; the task trigger refuses anything else.
const ACCEPTED = '.pdf,.png,.jpg,.jpeg,.gif,.bmp,.tif,.tiff,.heic,.heif,.webp';
const ACCEPTED_EXTENSIONS = ACCEPTED.split(',').map((ext) => ext.slice(1));

/**
 * The one Next Action screen of the Deed of Transfer (BRD QC 21 - QC 24).
 *
 * Every task of the lane opens it, and it shows the panel for the step the ticket is waiting on:
 * CS confirming the documents, Legal confirming or amending, CS revising a returned draft, Finance
 * confirming the payment position, or CS recording the signing. The Next Action wrapper hands it
 * the CASE, so the open task is what tells the steps apart.
 */
export default class DeedOfTransferNextAction extends LightningElement {
    @api recordId;
    logoWhite = LOGO_WHITE;
    accepted = ACCEPTED;

    @track view;
    route = '';
    comment = '';
    note = '';
    nothingOutstanding = false;
    signingDate = '';
    deedNumber = '';
    attestedById = '';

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
            this.view = await load({ recordId: this.recordId });
            this.signingDate = this.view.signingDate || this.today;
            this.deedNumber = this.view.deedNumber || '';
            this.attestedById = this.view.attestedById || '';
        } catch (error) {
            this.showToast('This screen could not be loaded', this.messageOf(error), 'error');
        } finally {
            this.isLoading = false;
        }
    }

    get today() {
        const now = new Date();
        const pad = (n) => String(n).padStart(2, '0');
        return `${now.getFullYear()}-${pad(now.getMonth() + 1)}-${pad(now.getDate())}`;
    }

    // ------------------------------------------------------------------ which step is showing
    get step() {
        return this.view ? this.view.openStep : null;
    }
    get isDocumentsStep() {
        return this.step === DOCUMENTS;
    }
    get isLegalStep() {
        return this.step === LEGAL;
    }
    get isReviseStep() {
        return this.step === REVISE;
    }
    get isPaymentStep() {
        return this.step === PAYMENT;
    }
    get isSigningStep() {
        return this.step === SIGNING;
    }
    get hasStep() {
        return !!this.step;
    }
    get nothingToDo() {
        return !!this.view && !this.step;
    }
    get nothingToDoMessage() {
        if (this.view && this.view.isDotLane === false) {
            return 'This ticket is not a Deed of Transfer, so this screen has nothing to do on it.';
        }
        if (this.view && this.view.status === 'Closed') {
            return 'This Deed of Transfer ticket is closed. Every step is done and the ticket can no '
                + 'longer be changed. A new request on this unit needs a new ticket.';
        }
        return 'There is no open task on this ticket. Open the ticket to see where it has got to.';
    }

    get pageTitle() {
        switch (this.step) {
            case DOCUMENTS: return 'Deed of Transfer - Document Confirmation';
            case LEGAL: return 'Deed of Transfer - Confirm or Amend (Legal)';
            case REVISE: return 'Deed of Transfer - Revise the Draft';
            case PAYMENT: return 'Deed of Transfer - Outstanding Payment (Finance)';
            case SIGNING: return 'Deed of Transfer - Signing';
            default: return 'Deed of Transfer';
        }
    }

    get completeLabel() {
        switch (this.step) {
            case DOCUMENTS: return 'Complete & Send to Legal';
            case LEGAL:
                if (this.route === 'confirm') return 'Confirm & Send to Customer';
                if (this.route === 'amend') return 'Return to CS for Amendment';
                return 'Choose a Route Above';
            case REVISE: return 'Re-submit to Legal';
            case PAYMENT: return 'Confirm & Complete Task';
            case SIGNING: return 'Complete Signing & Close Ticket';
            default: return 'Complete';
        }
    }

    get isBusy() {
        return this.isSaving || this.uploading || this.isLoading;
    }
    get isCompleteDisabled() {
        return this.isBusy || (this.isLegalStep && !this.route);
    }

    // ------------------------------------------------------------------ context strip
    get customerLabel() {
        return (this.view && this.view.customerName) || '--';
    }
    get unitLabel() {
        return (this.view && (this.view.unitName || this.view.bookingName)) || '--';
    }
    get projectLabel() {
        return (this.view && this.view.projectName) || '--';
    }
    get ownerLine() {
        if (!this.view || !this.view.openTaskOwner) return '';
        const days = this.view.openForDays || 0;
        const age = days === 0 ? 'opened today' : `open ${days} day${days === 1 ? '' : 's'}`;
        const mine = this.view.openTaskIsMine ? ' (you)' : '';
        return `With ${this.view.openTaskOwner}${mine} · ${age}`;
    }
    get notMine() {
        return !!this.view && this.hasStep && !this.view.openTaskIsMine;
    }

    // ------------------------------------------------------------------ folders
    folder(name) {
        const found = ((this.view && this.view.folders) || []).find((f) => f.name === name);
        if (!found) return null;
        return {
            ...found,
            rowClass: found.hasFile ? 'folder folder_in' : 'folder',
            icon: found.hasFile ? 'utility:check' : 'utility:upload',
            iconVariant: found.hasFile ? 'success' : 'warning',
            latest: found.hasFile
                ? `Latest: ${found.latestName} · ${found.latestOn}${found.fileCount > 1 ? ` · ${found.fileCount} files` : ''}`
                : 'Nothing uploaded yet'
        };
    }
    get documentFolders() {
        return [this.folder(DOC_REQUEST), this.folder(DOC_DRAFT)].filter(Boolean);
    }
    get draftFolders() {
        return [this.folder(DOC_DRAFT)].filter(Boolean);
    }
    get executedFolders() {
        return [this.folder(DOC_EXECUTED)].filter(Boolean);
    }
    get foldersMissing() {
        return !!this.view && this.view.isDotLane && !((this.view.folders || []).length);
    }

    // ------------------------------------------------------------------ Legal
    get rounds() {
        return ((this.view && this.view.rounds) || []).map((r) => ({
            ...r,
            key: `round-${r.round}`,
            commentText: r.comment || '--',
            closedText: r.closedOn || '--'
        }));
    }
    get hasEarlierRounds() {
        return this.rounds.length > 1;
    }
    get confirmClass() {
        return this.route === 'confirm' ? 'route-option route-option_on' : 'route-option';
    }
    get amendClass() {
        return this.route === 'amend' ? 'route-option route-option_on' : 'route-option';
    }
    get commentLabel() {
        return this.route === 'amend' ? 'What has to change (required)' : 'Note for the file (optional)';
    }
    get commentRequired() {
        return this.route === 'amend';
    }
    get draftLabel() {
        return (this.view && this.view.draftLabel) || 'No draft is pinned to this ticket.';
    }
    get hasDraft() {
        return !!this.view && !!this.view.draftId;
    }
    get roundLabel() {
        return this.view && this.view.round ? `Review round ${this.view.round}` : '';
    }

    handleConfirmRoute() {
        this.route = 'confirm';
    }
    handleAmendRoute() {
        this.route = 'amend';
    }

    // ------------------------------------------------------------------ Finance
    money(amount) {
        if (amount === null || amount === undefined) return '--';
        const code = (this.view && this.view.currencyCode) || 'LKR';
        try {
            return new Intl.NumberFormat('en-LK', { style: 'currency', currency: code }).format(amount);
        } catch (e) {
            return `${code} ${Number(amount).toLocaleString()}`;
        }
    }
    get saleValueLabel() {
        return this.money(this.view && this.view.saleValue);
    }
    get amountPaidLabel() {
        return this.money(this.view && this.view.amountPaid);
    }
    get amountDueLabel() {
        return this.money(this.view && this.view.amountDue);
    }
    get sendLine() {
        if (!this.view) return '';
        switch (this.view.sendStatus) {
            case 'Sent': return `Emailed to ${this.view.sentTo} on ${this.view.sentOn}.`;
            case 'Failed': return `The email FAILED: ${this.view.sendProblem || 'no reason given'}`
                + ' Customer Service can retry it from the Despatch panel on the ticket.';
            case 'Sending': return 'Being emailed to the customer now.';
            default: return 'Not emailed yet.';
        }
    }
    get sendNoticeClass() {
        if (!this.view) return 'notice';
        if (this.view.sendStatus === 'Sent') return 'notice notice_good';
        if (this.view.sendStatus === 'Failed') return 'notice notice_bad';
        return 'notice';
    }
    get sendNotDone() {
        return !!this.view && this.view.sendStatus !== 'Sent';
    }

    // ------------------------------------------------------------------ inputs
    handleComment(event) {
        this.comment = event.target.value;
    }
    handleNote(event) {
        this.note = event.target.value;
    }
    handleOutstanding(event) {
        this.nothingOutstanding = event.target.checked;
    }
    handleSigningDate(event) {
        this.signingDate = event.target.value;
    }
    handleDeedNumber(event) {
        this.deedNumber = event.target.value;
    }
    handleAttestedBy(event) {
        this.attestedById = event.detail.value;
    }
    get lawyerOptions() {
        return [{ label: '-- None --', value: '' }, ...((this.view && this.view.lawyerOptions) || [])];
    }

    // ------------------------------------------------------------------ CLM draft
    get caseId() {
        return (this.view && this.view.caseId) || this.recordId;
    }

    async handleClmFiled(event) {
        try {
            this.view = { ...this.view, folders: await refreshFolders({ recordId: this.recordId }) };
        } catch (ignored) {
            // the folder list catches up when the screen is opened again
        }
        this.showToast('Saved', `${event.detail.fileName} is in the DOT Draft folder.`, 'success');
    }

    // ------------------------------------------------------------------ files
    async handleUpload(event) {
        const input = event.target;
        const documentId = input.dataset.docId;
        const file = input.files && input.files[0];
        if (!file || !documentId) {
            return;
        }
        const extension = (file.name.split('.').pop() || '').toLowerCase();
        if (!file.name.includes('.') || !ACCEPTED_EXTENSIONS.includes(extension)) {
            this.showToast('Not an image or a PDF',
                `${file.name} cannot be used. Upload the scan as a PDF or an image.`, 'warning');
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
                input.value = null;
            } catch (cannotReset) {
                // the next different file still fires change
            }
        }
    }

    async openDraft() {
        await this.openFile(this.view.draftId);
    }

    async handleOpenLatest(event) {
        const folderName = event.currentTarget.dataset.folder;
        const found = ((this.view && this.view.folders) || []).find((f) => f.name === folderName);
        if (found && found.latestFileId) {
            await this.openFile(found.latestFileId);
        }
    }

    async openFile(fileId) {
        if (!fileId) return;
        try {
            const address = await getFileLink({ recordId: this.recordId, fileId });
            window.open(address, '_blank', 'noopener');
        } catch (error) {
            this.showToast('The file could not be opened', this.messageOf(error), 'error');
        }
    }

    // ------------------------------------------------------------------ completing
    async handleComplete() {
        const missing = this.whatIsMissing();
        if (missing.length) {
            this.showToast('Still to do', missing.join('; ') + '.', 'warning');
            return;
        }
        this.isSaving = true;
        try {
            let done;
            if (this.isDocumentsStep) {
                await completeDocuments({ recordId: this.recordId });
                done = 'Both documents are on file. The draft is now with Legal.';
            } else if (this.isLegalStep) {
                await legalDecision({ recordId: this.recordId, route: this.route, comment: this.comment });
                done = this.route === 'confirm'
                    ? 'Confirmed. The deed is being emailed to the customer and Finance has been asked to confirm the payment position.'
                    : 'Returned to Customer Service with your comment. A fresh review comes back to you once the draft is revised.';
            } else if (this.isReviseStep) {
                await resubmitDraft({ recordId: this.recordId, note: this.note });
                done = 'The revised draft is back with Legal.';
            } else if (this.isPaymentStep) {
                await confirmPayment({
                    recordId: this.recordId,
                    nothingOutstanding: this.nothingOutstanding,
                    remarks: this.note
                });
                done = 'Confirmed. Customer Service can now arrange the signing.';
            } else if (this.isSigningStep) {
                await recordSigning({
                    recordId: this.recordId,
                    signingDate: this.signingDate,
                    deedNumber: this.deedNumber,
                    attestedById: this.attestedById
                });
                done = 'The signing is recorded and the Deed of Transfer ticket is closed.';
            }
            this.showToast('Done', done, 'success');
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
     * What the screen can already see is missing, said in one go. The task trigger checks the same
     * things on the save; this only spares a round trip.
     */
    whatIsMissing() {
        const missing = [];
        if (this.isDocumentsStep) {
            this.documentFolders.filter((f) => !f.hasFile)
                .forEach((f) => missing.push(`Upload the ${f.name === DOC_REQUEST ? 'customer\'s request' : 'DOT draft'} into ${f.name}`));
            if (this.foldersMissing) missing.push('Wait for the document folders to be created, then reopen this screen');
        } else if (this.isLegalStep) {
            if (!this.route) missing.push('Choose Confirm & send, or Return for amendment');
            if (this.route === 'amend' && !(this.comment || '').trim()) {
                missing.push('Write what has to change - Customer Service has nothing to act on without it');
            }
        } else if (this.isPaymentStep) {
            if (!this.nothingOutstanding) {
                missing.push('Tick the confirmation that nothing is outstanding. If a balance is outstanding, tell Customer Service and leave this task open');
            }
        } else if (this.isSigningStep) {
            if (!this.signingDate) missing.push('Set the Signing Date');
            if (this.signingDate && this.signingDate > this.today) missing.push('The Signing Date cannot be in the future');
            this.executedFolders.filter((f) => !f.hasFile).forEach(() => missing.push('Upload the executed deed into Executed DOT'));
            if (this.sendNotDone) missing.push('The confirmed deed has not reached the customer yet - retry the send from the Despatch panel first');
        }
        return missing;
    }

    async refreshRecord() {
        try {
            const records = [{ recordId: this.recordId }];
            if (this.view && this.view.caseId && this.view.caseId !== this.recordId) {
                records.push({ recordId: this.view.caseId });
            }
            await notifyRecordUpdateAvailable(records);
        } catch (ignored) {
            // the record catches up on its own refresh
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
        // Only a failure stays up until closed: a "still to do" note would otherwise outlive the fix
        const mode = variant === 'error' ? 'sticky' : 'dismissable';
        this.dispatchEvent(new ShowToastEvent({ title, message, variant, mode }));
    }
}