import { LightningElement, api, track } from 'lwc';
import { ShowToastEvent } from 'lightning/platformShowToastEvent';
import { CloseActionScreenEvent } from 'lightning/actions';
import { notifyRecordUpdateAvailable } from 'lightning/uiRecordApi';
import { RefreshEvent } from 'lightning/refresh';
import LOGO_WHITE from '@salesforce/resourceUrl/Logo_White';
import { uploadFileToFolder } from 'c/sharePointUploader';

import load from '@salesforce/apex/DlpIssueController.load';
import refreshFolders from '@salesforce/apex/DlpIssueController.refreshFolders';
import getFileLink from '@salesforce/apex/DlpIssueController.getFileLink';
import saveTriage from '@salesforce/apex/DlpIssueController.saveTriage';
import addNote from '@salesforce/apex/DlpIssueController.addNote';
import regrade from '@salesforce/apex/DlpIssueController.regrade';
import reassign from '@salesforce/apex/DlpIssueController.reassign';
import resolve from '@salesforce/apex/DlpIssueController.resolve';
import confirmClosure from '@salesforce/apex/DlpIssueController.confirmClosure';
import dispute from '@salesforce/apex/DlpIssueController.dispute';

const TRIAGE = 'DLP Ticket Triage';
const RESOLUTION = 'DLP Issue Resolution';
const ACK = 'DLP Customer Acknowledgement';

const DEFECT_PHOTOS = 'Defect Photos';
const RESOLUTION_PHOTOS = 'Resolution Photos';

const CLOSE_EMAIL = 'Confirmed by Email';
const CLOSE_CALL = 'Confirmed by Call';

const ACCEPTED = '.jpg,.jpeg,.png,.pdf';
const ACCEPTED_EXTENSIONS = ACCEPTED.split(',').map((ext) => ext.slice(1));

/**
 * The one Next Action screen of the DLP lane (BRD QC 15 - QC 18).
 *
 * Every DLP task opens it, and it shows the step the ticket is waiting on: the DLP Manager's triage
 * (severity and team), the resolution (follow-up notes, re-grade, re-assign, and what was done), or
 * the customer's acknowledgement (closed on an email or a call, or not fixed). The wrapper hands it
 * the CASE; the open task tells the steps apart.
 */
export default class DlpIssueNextAction extends LightningElement {
    @api recordId;
    logoWhite = LOGO_WHITE;
    accepted = ACCEPTED;

    @track view;
    severity = '';
    team = '';
    note = '';
    followUp = '';
    change = '';
    changeReason = '';
    resolutionDetails = '';
    resolvedBy = '';
    resolvedOn = '';
    route = '';
    reference = '';
    confirmedOn = '';
    disputeReason = '';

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
            this.severity = this.view.severity || '';
            this.team = this.view.team || '';
            this.resolutionDetails = this.view.resolutionDetails || '';
            this.resolvedBy = this.view.resolvedBy || '';
            this.resolvedOn = this.view.resolvedOn || this.today;
            this.confirmedOn = this.today;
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
    get isTriageStep() {
        return this.step === TRIAGE;
    }
    get isResolutionStep() {
        return this.step === RESOLUTION;
    }
    get isAckStep() {
        return this.step === ACK;
    }
    get showsSla() {
        return !!this.view && !!this.view.severity;
    }
    get canAct() {
        return !!this.view && !!this.step && this.view.canAct;
    }
    get readOnly() {
        return !!this.view && !!this.step && !this.view.canAct;
    }
    get nothingToDo() {
        return !!this.view && !this.step;
    }
    get nothingToDoMessage() {
        if (this.view && this.view.isDlpLane === false) {
            return 'This ticket is not a DLP Issue, so this screen has nothing to do on it.';
        }
        if (this.view && this.view.status === 'Issue Closed') {
            return `This DLP ticket is closed (${this.view.closureMethod || 'closed'}). A closed ticket cannot be `
                + 'changed; if the defect comes back, a new ticket is raised.';
        }
        return 'There is no open task on this ticket. Open the ticket to see where it has got to.';
    }
    get pageTitle() {
        switch (this.step) {
            case TRIAGE: return 'DLP Issue - Triage';
            case RESOLUTION: return 'DLP Issue - Resolution';
            case ACK: return 'DLP Issue - Customer Acknowledgement';
            default: return 'DLP Issue';
        }
    }
    get showsComplete() {
        return this.canAct && (this.isTriageStep || this.isResolutionStep || (this.isAckStep && !!this.route));
    }
    get completeLabel() {
        switch (this.step) {
            case TRIAGE: return 'Save Triage & Start SLA';
            case RESOLUTION: return 'Send to Customer for Acknowledgement';
            case ACK:
                return this.route === 'dispute' ? 'Return to In-Progress' : 'Close the Ticket';
            default: return 'Complete';
        }
    }
    get isBusy() {
        return this.isSaving || this.uploading || this.isLoading;
    }
    get isCompleteDisabled() {
        return this.isBusy;
    }

    // ------------------------------------------------------------------ context
    get customerLabel() {
        return (this.view && this.view.customerName) || '--';
    }
    get unitLabel() {
        if (!this.view) return '--';
        const tower = this.view.tower ? ` (${this.view.tower})` : '';
        return `${this.view.unitName || '--'}${tower}`;
    }
    get windowLabel() {
        return (this.view && this.view.dlpWindow) || '--';
    }
    get locationLabel() {
        return (this.view && this.view.location) || '--';
    }
    get originLabel() {
        if (!this.view) return '--';
        const preference = this.view.contactPreference ? ` · prefers ${this.view.contactPreference}` : '';
        return `${this.view.origin || '--'}${preference}`;
    }
    get ownerLine() {
        if (!this.view || !this.view.openTaskOwner) return '';
        const days = this.view.openForDays || 0;
        const age = days === 0 ? 'opened today' : `open ${days} day${days === 1 ? '' : 's'}`;
        const mine = this.view.openTaskIsMine ? ' (you)' : '';
        return `${this.view.status} · with ${this.view.openTaskOwner}${mine} · ${age}`;
    }
    get clockClass() {
        if (!this.view) return 'notice';
        if (this.view.overdue) return 'notice notice_bad';
        return this.view.clock === 'stopped' ? 'notice notice_good' : 'notice';
    }

    // ------------------------------------------------------------------ options
    get severityOptions() {
        return (this.view && this.view.severityOptions) || [];
    }
    get teamOptions() {
        return ((this.view && this.view.teams) || []).map((t) => ({
            label: t.members ? `${t.name} (${t.members} member${t.members === 1 ? '' : 's'})` : `${t.name} (no members)`,
            value: t.name
        }));
    }
    get noTeams() {
        return !!this.view && !(this.view.teams || []).length;
    }
    get teamIsEmpty() {
        const chosen = ((this.view && this.view.teams) || []).find((t) => t.name === this.team);
        return !!chosen && !chosen.members;
    }

    // ------------------------------------------------------------------ folders
    folder(name) {
        const found = ((this.view && this.view.folders) || []).find((f) => f.name === name);
        if (!found) return null;
        return {
            ...found,
            rowClass: found.hasFile ? 'folder folder_in' : 'folder',
            latest: found.hasFile
                ? `Latest: ${found.latestName}${found.fileCount > 1 ? ` · ${found.fileCount} files` : ''}`
                : 'No photos yet'
        };
    }
    get defectFolder() {
        return this.folder(DEFECT_PHOTOS);
    }
    get resolutionFolder() {
        return this.folder(RESOLUTION_PHOTOS);
    }

    // ------------------------------------------------------------------ timeline
    get timeline() {
        return (this.view && this.view.timeline) || [];
    }
    get hasTimeline() {
        return this.timeline.length > 0;
    }

    // ------------------------------------------------------------------ routes
    get isRegrade() {
        return this.change === 'regrade';
    }
    get isReassign() {
        return this.change === 'reassign';
    }
    get regradeClass() {
        return this.isRegrade ? 'route-option route-option_on' : 'route-option';
    }
    get reassignClass() {
        return this.isReassign ? 'route-option route-option_on' : 'route-option';
    }
    handleRegradeRoute() {
        this.change = this.isRegrade ? '' : 'regrade';
        this.changeReason = '';
        this.severity = this.view.severity;
    }
    handleReassignRoute() {
        this.change = this.isReassign ? '' : 'reassign';
        this.changeReason = '';
        this.team = this.view.team;
    }
    get emailClass() {
        return this.route === 'email' ? 'route-option route-option_on' : 'route-option';
    }
    get callClass() {
        return this.route === 'call' ? 'route-option route-option_on' : 'route-option';
    }
    get disputeClass() {
        return this.route === 'dispute' ? 'route-option route-option_on' : 'route-option';
    }
    get isClosingRoute() {
        return this.route === 'email' || this.route === 'call';
    }
    get isDisputeRoute() {
        return this.route === 'dispute';
    }
    get referenceLabel() {
        return this.route === 'call' ? 'Note of the call (who, what they confirmed)' : 'Email reference (subject, sender, time)';
    }
    handleEmailRoute() {
        this.route = 'email';
    }
    handleCallRoute() {
        this.route = 'call';
    }
    handleDisputeRoute() {
        this.route = 'dispute';
    }

    // ------------------------------------------------------------------ inputs
    handleSeverity(event) {
        this.severity = event.detail.value;
    }
    handleTeam(event) {
        this.team = event.detail.value;
    }
    handleNote(event) {
        this.note = event.target.value;
    }
    handleFollowUp(event) {
        this.followUp = event.target.value;
    }
    handleChangeReason(event) {
        this.changeReason = event.target.value;
    }
    handleResolutionDetails(event) {
        this.resolutionDetails = event.target.value;
    }
    handleResolvedBy(event) {
        this.resolvedBy = event.target.value;
    }
    handleResolvedOn(event) {
        this.resolvedOn = event.target.value;
    }
    handleReference(event) {
        this.reference = event.target.value;
    }
    handleConfirmedOn(event) {
        this.confirmedOn = event.target.value;
    }
    handleDisputeReason(event) {
        this.disputeReason = event.target.value;
    }

    // ------------------------------------------------------------------ actions within the step
    async handleAddNote() {
        if (!this.followUp || !this.followUp.trim()) {
            this.showToast('Nothing to add', 'Write the follow-up note first.', 'warning');
            return;
        }
        // A refused save keeps what was typed, so it can be corrected and sent again
        if (await this.run(() => addNote({ recordId: this.recordId, note: this.followUp }), 'Note added',
            'The follow-up is on the ticket\'s timeline.', false)) {
            this.followUp = '';
        }
    }
    async handleRegrade() {
        if (await this.run(() => regrade({ recordId: this.recordId, severity: this.severity, reason: this.changeReason }),
            'Severity changed', `The ticket is now ${this.severity}; the SLA clock restarted.`, false)) {
            this.change = '';
            this.changeReason = '';
        }
    }
    async handleReassign() {
        if (await this.run(() => reassign({ recordId: this.recordId, team: this.team, reason: this.changeReason }),
            'Team changed', `${this.team} has been told.`, false)) {
            this.change = '';
            this.changeReason = '';
        }
    }

    // ------------------------------------------------------------------ completing the step
    async handleComplete() {
        if (this.isTriageStep) {
            if (!this.severity || !this.team) {
                this.showToast('Both are required', 'Choose the severity and the concerned team.', 'warning');
                return;
            }
            await this.run(() => saveTriage({ recordId: this.recordId, severity: this.severity, team: this.team, note: this.note }),
                'Triage saved', `${this.severity} ticket assigned to ${this.team}. The SLA clock has started.`, true);
        } else if (this.isResolutionStep) {
            if (!this.resolutionDetails || !this.resolvedBy || !this.resolvedOn) {
                this.showToast('The resolution is required', 'Record what was done, by whom and when.', 'warning');
                return;
            }
            await this.run(() => resolve({ recordId: this.recordId, details: this.resolutionDetails,
                resolvedBy: this.resolvedBy, resolvedOn: this.resolvedOn }),
                'Sent to the customer', 'The customer has been told on the Customer App and by email. The SLA clock has stopped.', true);
        } else if (this.isAckStep && this.isDisputeRoute) {
            await this.run(() => dispute({ recordId: this.recordId, reason: this.disputeReason }),
                'Back to In-Progress', 'The team has been told; the SLA clock has resumed.', true);
        } else if (this.isAckStep && this.isClosingRoute) {
            await this.run(() => confirmClosure({ recordId: this.recordId,
                method: this.route === 'call' ? CLOSE_CALL : CLOSE_EMAIL,
                reference: this.reference, confirmedOn: this.confirmedOn }),
                'Ticket closed', 'The ticket is closed with the customer\'s confirmation.', true);
        }
    }

    async run(action, title, message, closeAfter) {
        this.isSaving = true;
        try {
            await action();
            this.showToast(title, message, 'success');
            await this.refreshRecord();
            this.dispatchEvent(new RefreshEvent());
            if (closeAfter) {
                this.handleCancel();
            } else {
                this.view = await load({ recordId: this.recordId });
            }
            return true;
        } catch (error) {
            this.showToast('Not saved', this.messageOf(error), 'error');
            return false;
        } finally {
            this.isSaving = false;
        }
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
            this.showToast('Not a photo', `${file.name} cannot be used. Upload a JPG or PNG photo, or a PDF.`, 'warning');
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
    async handleOpenLatest(event) {
        const folderName = event.currentTarget.dataset.folder;
        const found = ((this.view && this.view.folders) || []).find((f) => f.name === folderName);
        if (!found || !found.latestFileId) {
            return;
        }
        try {
            const address = await getFileLink({ recordId: this.recordId, fileId: found.latestFileId });
            window.open(address, '_blank');
        } catch (error) {
            this.showToast('The file could not be opened', this.messageOf(error), 'error');
        }
    }

    // ------------------------------------------------------------------ plumbing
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
        const mode = variant === 'error' ? 'sticky' : 'dismissable';
        this.dispatchEvent(new ShowToastEvent({ title, message, variant, mode }));
    }
}