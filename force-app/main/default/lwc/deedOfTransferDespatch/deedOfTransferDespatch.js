import { LightningElement, api } from 'lwc';
import { ShowToastEvent } from 'lightning/platformShowToastEvent';
import { notifyRecordUpdateAvailable } from 'lightning/uiRecordApi';
import getDespatch from '@salesforce/apex/DeedOfTransferController.getDespatch';
import retrySend from '@salesforce/apex/DeedOfTransferController.retrySend';
import getFileLink from '@salesforce/apex/DeedOfTransferController.getFileLink';

/**
 * The Despatch panel of a Deed of Transfer ticket: did the confirmed deed reach the customer
 * (BRD QC 23.8), and - when it did not - why, with Retry for Customer Service (QC 23.7).
 */
export default class DeedOfTransferDespatch extends LightningElement {
    @api recordId;
    view;
    error;
    busy = false;

    connectedCallback() {
        this.refresh();
    }

    async refresh() {
        try {
            this.view = await getDespatch({ recordId: this.recordId });
            this.error = undefined;
        } catch (e) {
            this.error = this.messageOf(e);
        }
    }

    get applies() {
        return !!this.view && this.view.isDotLane;
    }
    get status() {
        return (this.view && this.view.sendStatus) || 'Not sent yet';
    }
    get pillClass() {
        const base = 'pill';
        switch (this.view && this.view.sendStatus) {
            case 'Sent': return `${base} pill_good`;
            case 'Failed': return `${base} pill_bad`;
            case 'Sending': return `${base} pill_busy`;
            default: return base;
        }
    }
    get isSent() {
        return !!this.view && this.view.sendStatus === 'Sent';
    }
    get isFailed() {
        return !!this.view && this.view.sendStatus === 'Failed';
    }
    get isSending() {
        return !!this.view && this.view.sendStatus === 'Sending';
    }
    get notYet() {
        return !!this.view && !this.view.sendStatus;
    }
    get hasDraft() {
        return !!this.view && !!this.view.draftId;
    }
    get retryDisabled() {
        return this.busy;
    }

    async handleRetry() {
        this.busy = true;
        try {
            this.view = await retrySend({ recordId: this.recordId });
            this.toast('Sent', `The confirmed deed was emailed to ${this.view.sentTo}.`, 'success');
            await notifyRecordUpdateAvailable([{ recordId: this.recordId }]);
        } catch (e) {
            this.toast('Not sent', this.messageOf(e), 'error');
            await this.refresh();
        } finally {
            this.busy = false;
        }
    }

    async handleOpen() {
        try {
            const address = await getFileLink({ recordId: this.recordId, fileId: this.view.draftId });
            window.open(address, '_blank', 'noopener');
        } catch (e) {
            this.toast('The file could not be opened', this.messageOf(e), 'error');
        }
    }

    handleRefresh() {
        this.refresh();
    }

    messageOf(e) {
        return e?.body?.message || e?.message || 'Something went wrong.';
    }

    toast(title, message, variant) {
        this.dispatchEvent(new ShowToastEvent({ title, message, variant, mode: variant === 'success' ? 'dismissable' : 'sticky' }));
    }
}