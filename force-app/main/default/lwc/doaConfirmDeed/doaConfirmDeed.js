import { LightningElement, api } from 'lwc';
import { ShowToastEvent } from 'lightning/platformShowToastEvent';
import { CloseActionScreenEvent } from 'lightning/actions';
import { notifyRecordUpdateAvailable } from 'lightning/uiRecordApi';
import { RefreshEvent } from 'lightning/refresh';
import LOGO_WHITE from '@salesforce/resourceUrl/Logo_White';

import load from '@salesforce/apex/DoaConfirmDeedController.load';
import confirm from '@salesforce/apex/DoaConfirmDeedController.confirm';

/**
 * Next Action of Legal's "Confirm / amend DOA" task (BRD DOA 08 - DOA 09).
 *
 * Legal generates the Deed of Assignment from the team's CLM template, reads it and confirms.
 * Confirming files that PDF in Confirmed DOA, closes the task and emails the same PDF to the
 * customer - all or nothing.
 */
export default class DoaConfirmDeed extends LightningElement {
    @api recordId;
    logoWhite = LOGO_WHITE;

    view;
    remarks = '';
    clmDgpId = null;
    isLoading = false;
    isSaving = false;

    connectedCallback() {
        if (this.recordId) {
            this.loadEverything();
        }
    }

    async loadEverything() {
        this.isLoading = true;
        try {
            this.view = await load({ recordId: this.recordId });
        } catch (error) {
            this.showToast('This screen could not be loaded', this.messageOf(error), 'error');
        } finally {
            this.isLoading = false;
        }
    }

    // ------------------------------------------------------------------ view
    get hasStep() {
        return !!this.view && this.view.hasStep;
    }
    get nothingToDo() {
        return !!this.view && !this.view.hasStep && !!this.view.message;
    }
    get caseId() {
        return (this.view && this.view.caseId) || this.recordId;
    }
    get assignorLabel() {
        return (this.view && this.view.assignor) || '--';
    }
    get assigneeLabel() {
        return (this.view && this.view.assignee) || '--';
    }
    get unitLabel() {
        if (!this.view) return '--';
        const unit = this.view.unitName;
        const project = this.view.projectName;
        if (unit && project) return project + ' - ' + unit;
        return unit || project || '--';
    }
    get settlementLabel() {
        return (this.view && this.view.settlement) || '--';
    }
    get hasEarlierVersions() {
        return !!this.view && this.view.confirmedVersions > 0;
    }
    get earlierVersionsLabel() {
        const count = this.view ? this.view.confirmedVersions : 0;
        return count === 1
            ? 'One earlier version is already in Confirmed DOA. It stays there.'
            : `${count} earlier versions are already in Confirmed DOA. They stay there.`;
    }
    get sendNote() {
        const to = this.view && this.view.sendTo;
        return to
            ? `Confirming files the deed in Confirmed DOA, closes this task and emails the deed to ${to}. `
                + 'If the email cannot be sent, nothing is closed and you can try again.'
            : 'There is no email address on the ticket. Add the customer\'s email to the ticket before confirming.';
    }
    get confirmDisabled() {
        return this.isSaving || this.isLoading || !this.clmDgpId;
    }

    // ------------------------------------------------------------------ input
    handleClmReady(event) {
        this.clmDgpId = event.detail.dgpId;
    }
    handleClmCleared() {
        this.clmDgpId = null;
    }
    handleRemarks(event) {
        this.remarks = event.target.value;
    }

    // ------------------------------------------------------------------ confirm
    async handleConfirm() {
        if (!this.clmDgpId) {
            this.showToast('Generate it first', 'Generate the deed and wait for its preview.', 'warning');
            return;
        }
        this.isSaving = true;
        try {
            await confirm({ recordId: this.recordId, dgpId: this.clmDgpId, remarks: this.remarks });
            const panel = this.template.querySelector('c-case-clm-document');
            if (panel) {
                panel.markUsed();
            }
            this.showToast('Done', 'The deed is filed in Confirmed DOA and has been emailed to the customer.', 'success');
            await this.refreshRecord();
            this.dispatchEvent(new RefreshEvent());
            this.handleCancel();
        } catch (error) {
            this.showToast('That could not be done', this.messageOf(error), 'error');
        } finally {
            this.isSaving = false;
        }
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
        return (error && error.body && error.body.message) || (error && error.message) || 'Something went wrong.';
    }

    showToast(title, message, variant) {
        const mode = variant === 'success' ? 'dismissable' : 'sticky';
        this.dispatchEvent(new ShowToastEvent({ title, message, variant, mode }));
    }
}