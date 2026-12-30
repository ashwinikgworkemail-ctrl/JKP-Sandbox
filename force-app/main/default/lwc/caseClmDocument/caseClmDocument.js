import { LightningElement, api } from 'lwc';
import generateDocument from '@salesforce/apex/DocGenController.generateDocument';
import getStatus from '@salesforce/apex/DocGenController.getStatus';
import getPreviewUrl from '@salesforce/apex/DocGenController.getPreviewUrl';
import beforeGenerate from '@salesforce/apex/CaseClmDocuments.beforeGenerate';
import fileDocument from '@salesforce/apex/CaseClmDocuments.fileDocument';
import discard from '@salesforce/apex/CaseClmDocuments.discard';

const POLL_INTERVAL_MS = 3000;
const MAX_POLL_ATTEMPTS = 40;

/**
 * The team's CLM document inside a case lane's Next Action screen.
 *
 * Generation, status and preview are the team's own DocGenController - the same template and PDF as
 * their letter buttons. What happens to the PDF is the lane's business:
 *   mode "send" - the panel only produces it and fires "ready" with the generation id; the lane's
 *                 Confirm / Send button files it and emails it as the step closes.
 *   mode "file" - the panel saves it into the named ticket folder ("Save to <folder>") and fires
 *                 "filed"; the draft then counts like an upload.
 * A generated PDF that is not used is removed from Salesforce when the screen closes.
 */
export default class CaseClmDocument extends LightningElement {
    @api recordId;
    @api configKey;
    @api needsLawyer = false;
    @api mode = 'send';
    @api folderName;
    @api heading = 'Generate the document';
    @api hint;
    @api disabled = false;

    isConnected = false;
    isWorking = false;
    workingMessage = '';
    errorMessage;
    dgpId;
    pdfUrl;
    pollCount = 0;
    pollTimer;
    used = false;
    filedName;
    lawyerId;
    deedNumber;

    connectedCallback() {
        this.isConnected = true;
    }

    disconnectedCallback() {
        this.isConnected = false;
        this.clearTimer();
        this.throwAwayUnused();
    }

    // ---------------------------------------------------------------- for the lane screen
    /** The generation id of the previewed document, or null while there is none. */
    @api
    get generatedId() {
        return this.pdfUrl && !this.used ? this.dgpId : null;
    }

    /** The lane used the document (it was filed and sent) - keep it out of the clean-up. */
    @api
    markUsed() {
        this.used = true;
    }

    // ---------------------------------------------------------------- view state
    get isFileMode() {
        return this.mode === 'file';
    }
    get hasPreview() {
        return !!this.pdfUrl;
    }
    get showGenerateButton() {
        return !this.needsLawyer && !this.filedName;
    }
    get generateLabel() {
        return this.dgpId ? 'Generate again' : 'Generate';
    }
    get generateDisabled() {
        return this.disabled || this.isWorking;
    }
    get showSave() {
        return this.isFileMode && this.hasPreview && !this.filedName;
    }
    get saveLabel() {
        return 'Save to ' + (this.folderName || 'the ticket');
    }
    get saveDisabled() {
        return this.disabled || this.isWorking || !this.hasPreview;
    }
    get readyNote() {
        return this.isFileMode
            ? 'Read it, then save it to ' + this.folderName + '.'
            : 'This is the document the customer will receive when you confirm below.';
    }
    get showPicker() {
        return this.needsLawyer && !this.filedName;
    }

    // ---------------------------------------------------------------- lawyer picker
    handleLawyerSelect(event) {
        if (event.detail.lawyerId !== this.lawyerId) {
            this.reset();
        }
        this.lawyerId = event.detail.lawyerId;
        this.deedNumber = event.detail.deedNumber;
    }

    handleLawyerClear() {
        this.lawyerId = undefined;
        this.deedNumber = undefined;
        this.reset();
    }

    handleLawyerGenerate(event) {
        this.lawyerId = event.detail.lawyerId;
        this.deedNumber = event.detail.deedNumber;
        this.generate();
    }

    handleGenerate() {
        this.generate();
    }

    // ---------------------------------------------------------------- generation
    async generate() {
        if (this.disabled || this.isWorking) {
            return;
        }
        if (this.needsLawyer && !this.lawyerId) {
            this.errorMessage = 'Select the lawyer first.';
            return;
        }
        this.reset();
        this.isWorking = true;
        this.workingMessage = 'Generating the document...';
        try {
            await beforeGenerate({ caseId: this.recordId, configKey: this.configKey });
            const result = await generateDocument({
                recordId: this.recordId,
                configKey: this.configKey,
                lawyerId: this.needsLawyer ? this.lawyerId : null,
                deedNumber: this.needsLawyer ? this.deedNumber : null
            });
            if (!this.isConnected) {
                return;
            }
            if (!result || !result.isSuccess || !result.dgpId) {
                throw new Error((result && result.errorMessage) || 'The document could not be generated.');
            }
            this.dgpId = result.dgpId;
            this.pollCount = 0;
            await this.checkStatus();
        } catch (error) {
            this.fail(error);
        }
    }

    async checkStatus() {
        if (!this.isConnected || !this.dgpId) {
            return;
        }
        try {
            this.workingMessage = 'Waiting for the document...';
            const status = await getStatus({ dgpId: this.dgpId });
            if (!this.isConnected) {
                return;
            }
            if (status.status === 'Success') {
                this.workingMessage = 'Loading the preview...';
                const url = await getPreviewUrl({ recordId: this.recordId, dgpId: this.dgpId });
                if (!url) {
                    throw new Error('The preview could not be opened.');
                }
                this.pdfUrl = url;
                this.isWorking = false;
                if (!this.isFileMode) {
                    this.dispatchEvent(new CustomEvent('ready', { detail: { dgpId: this.dgpId } }));
                }
                return;
            }
            if (status.status === 'Failure') {
                throw new Error('The document could not be generated. ' + (status.message || ''));
            }
            this.pollCount += 1;
            if (this.pollCount >= MAX_POLL_ATTEMPTS) {
                throw new Error('The document is taking too long. Try Generate again in a minute.');
            }
            // eslint-disable-next-line @lwc/lwc/no-async-operation
            this.pollTimer = setTimeout(() => {
                this.pollTimer = undefined;
                this.checkStatus();
            }, POLL_INTERVAL_MS);
        } catch (error) {
            this.fail(error);
        }
    }

    // ---------------------------------------------------------------- file mode
    async handleSave() {
        if (this.saveDisabled) {
            return;
        }
        this.isWorking = true;
        this.workingMessage = 'Saving to ' + this.folderName + '...';
        this.errorMessage = undefined;
        try {
            const filed = await fileDocument({
                caseId: this.recordId, dgpId: this.dgpId, folderName: this.folderName
            });
            this.used = true;
            this.filedName = filed.fileName;
            this.pdfUrl = undefined;
            this.isWorking = false;
            this.dispatchEvent(new CustomEvent('filed', { detail: filed }));
        } catch (error) {
            this.fail(error);
        }
    }

    /** The preview box is small inside a modal; the same PDF in a full browser tab is easier to read. */
    handleOpenInNewTab() {
        if (this.pdfUrl) {
            window.open(this.pdfUrl, '_blank', 'noopener');
        }
    }

    handleAnother() {
        this.filedName = undefined;
        this.reset();
    }

    // ---------------------------------------------------------------- housekeeping
    reset() {
        this.clearTimer();
        this.throwAwayUnused();
        this.dgpId = undefined;
        this.pdfUrl = undefined;
        this.used = false;
        this.isWorking = false;
        this.errorMessage = undefined;
        this.dispatchEvent(new CustomEvent('cleared'));
    }

    throwAwayUnused() {
        if (this.dgpId && !this.used) {
            const dgpId = this.dgpId;
            this.dgpId = undefined;
            discard({ caseId: this.recordId, dgpId }).catch(() => {});
        }
    }

    clearTimer() {
        if (this.pollTimer) {
            clearTimeout(this.pollTimer);
            this.pollTimer = undefined;
        }
    }

    fail(error) {
        this.clearTimer();
        if (!this.isConnected) {
            return;
        }
        this.isWorking = false;
        this.errorMessage = (error && error.body && error.body.message)
            || (error && error.message) || 'Something went wrong.';
    }
}