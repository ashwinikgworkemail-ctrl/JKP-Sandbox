import { LightningElement, api, track } from 'lwc';
import { ShowToastEvent } from 'lightning/platformShowToastEvent';
import { CloseActionScreenEvent } from 'lightning/actions';
import { notifyRecordUpdateAvailable } from 'lightning/uiRecordApi';
import { RefreshEvent } from 'lightning/refresh';
import LOGO_WHITE from '@salesforce/resourceUrl/Logo_White';

import load from '@salesforce/apex/DeedOfCancellationController.load';
import serve from '@salesforce/apex/DeedOfCancellationController.serve';
import hold from '@salesforce/apex/DeedOfCancellationController.hold';

const NOTICE = 'Serve the Notice of Termination';
const LETTER = 'Serve the Letter of Termination';

/**
 * The one Next Action screen of the Deed of Cancellation lane.
 *
 * The lane has exactly two moments a person acts - the Notice of Termination and then the Letter -
 * and both offer the same two choices. So this screen is one shape shown twice, with the wording
 * and the consequences changing between them.
 *
 * It leads with the money and the chain so far, because an officer deciding whether to terminate
 * somebody's home purchase should be able to see what was demanded, when, and how much of it is
 * interest, without leaving the screen.
 */
export default class DeedOfCancellationNextAction extends LightningElement {
    @api recordId;
    logoWhite = LOGO_WHITE;

    @track view;
    remarks = '';
    holdReason = '';
    choice = '';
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

    // ------------------------------------------------------------------ which step
    get hasStep() {
        return !!this.view && !!this.view.openStep;
    }
    get isNoticeStep() { return this.hasStep && this.view.openStep === NOTICE; }
    get isLetterStep() { return this.hasStep && this.view.openStep === LETTER; }

    get nothingToDo() {
        return !!this.view && !this.view.openStep;
    }
    get nothingToDoMessage() {
        if (this.view && this.view.isCancellationLane === false) {
            return 'This screen covers Deed of Cancellation tickets. This one is not, so there is '
                + 'nothing for it to do here.';
        }
        if (this.view && this.view.status === 'Closed') {
            return this.view.closedBecause === 'Payment confirmed'
                ? 'The customer paid and this ticket closed itself. Nothing further is needed, and '
                  + 'anything that was queued was withdrawn rather than sent.'
                : 'The Letter of Termination has gone and this ticket is closed. The booking is now '
                  + 'with the Sale Order Cancellation lane, which has its own approvals before any '
                  + 'money moves.';
        }
        if (this.view && this.view.chainPaused) {
            return this.view.chainPausedReason
                || 'A part payment has been received, so the reminder chain is held.';
        }
        if (this.view && this.view.noticeServed && !this.view.letterServed) {
            const left = this.view.daysLeftOnNotice;
            return 'The Notice of Termination has been served and the '
                + this.view.noticeWindowDays + '-day window is running'
                + (left !== null && left !== undefined
                    ? ` - ${left > 0 ? left + ' days left' : 'it has now lapsed'}.`
                    : '.')
                + ' Nothing is asked of anybody until it is up.';
        }
        return 'There is nothing for you to do on this ticket right now. The reminders go out on '
            + 'their own and cannot be held - the first point anybody can act is the Notice of '
            + 'Termination.';
    }

    get pageTitle() {
        if (this.isNoticeStep) return 'Notice of Termination';
        if (this.isLetterStep) return 'Letter of Termination';
        return 'Deed of Cancellation';
    }
    get isBusy() {
        return this.isSaving || this.isLoading;
    }

    // ------------------------------------------------------------------ labels
    get customerLabel() { return (this.view && this.view.customer) || '--'; }
    get bookingLabel()  { return (this.view && this.view.bookingName) || '--'; }
    get unitLabel()     { return (this.view && this.view.unitName) || '--'; }
    get trancheLabel()  { return (this.view && this.view.trancheName) || '--'; }

    get principalLabel() { return this.moneyOf(this.view && this.view.principal); }
    get interestLabel()  { return this.moneyOf(this.view && this.view.interest); }
    get totalLabel()     { return this.moneyOf(this.view && this.view.total); }

    moneyOf(value) {
        if (value === null || value === undefined || value === '') return '--';
        const n = Number(value);
        return Number.isFinite(n) ? n.toLocaleString(undefined, { minimumFractionDigits: 2 }) : String(value);
    }

    get interestNote() {
        if (!this.view || !this.view.interestTo) return '';
        return `Interest is worked out to ${this.view.interestTo} and keeps accruing daily until `
            + 'the payment is confirmed. It is shown apart from the principal because every letter '
            + 'has to state the two separately.';
    }

    /** The chain so far, as rows - so the officer can see what the customer has already had. */
    get chainRows() {
        if (!this.view) return [];
        const rows = [
            { key: 'demand', label: 'Tranche calling letter', on: this.view.demandLetterDate },
            { key: 'r1', label: '1st reminder', on: this.view.firstReminder },
            { key: 'r2', label: '2nd reminder', on: this.view.secondReminder },
            { key: 'r3', label: 'Final reminder', on: this.view.finalReminder },
            { key: 'legal', label: 'Legal notified',
              on: this.view.legalNotified ? String(this.view.legalNotified).slice(0, 10) : null },
            { key: 'notice', label: 'Notice of Termination served', on: this.view.noticeServed },
            { key: 'letter', label: 'Letter of Termination served', on: this.view.letterServed }
        ];
        return rows.map((r) => ({
            ...r,
            when: r.on || 'not yet',
            rowClass: r.on ? 'chain chain_done' : 'chain',
            icon: r.on ? 'utility:check' : 'utility:clock',
            iconVariant: r.on ? 'success' : 'warning'
        }));
    }

    get holdHistory() {
        if (!this.view) return null;
        if (this.isNoticeStep && this.view.noticeHeld) {
            return `Held on ${this.view.noticeHeld}: ${this.view.noticeHoldReason || 'no reason recorded'}`;
        }
        if (this.isLetterStep && this.view.letterHeld) {
            return `Held on ${this.view.letterHeld}: ${this.view.letterHoldReason || 'no reason recorded'}`;
        }
        return null;
    }

    get sendConsequence() {
        if (this.isNoticeStep) {
            return `The notice goes to the customer and a ${this.view.noticeWindowDays}-day window `
                + 'starts from today. If they settle inside it, this ticket closes itself and '
                + 'nothing further happens.';
        }
        return 'The sale is terminated. This ticket closes, Legal is told, and a Sale Order '
            + 'Cancellation ticket is raised against the booking. Nothing is refunded or cancelled '
            + 'by this step - that lane needs the signed customer refund letter and its own '
            + 'approvals first.';
    }

    get holdConsequence() {
        return 'The step stays open and you decide later. A hold does NOT pause the interest and '
            + 'does NOT stop the clock - it records that you looked at this and chose to wait, and '
            + 'why. The customer is told nothing.';
    }

    // ------------------------------------------------------------------ the choice
    get choices() {
        return [
            { label: 'Send it', value: 'SEND' },
            { label: 'Hold it, and say why', value: 'HOLD' }
        ];
    }
    get isSending() { return this.choice === 'SEND'; }
    get isHolding() { return this.choice === 'HOLD'; }
    get hasChoice() { return this.choice === 'SEND' || this.choice === 'HOLD'; }

    get actionLabel() {
        if (this.isHolding) return 'Record the Hold';
        if (this.isNoticeStep) return 'Send the Notice';
        if (this.isLetterStep) return 'Send the Letter & Terminate';
        return 'Confirm';
    }

    handleChoice(event) {
        this.choice = event.detail.value;
        if (this.choice !== 'SEND') {
            this.clmDgpId = null;
        }
    }

    // ------------------------------------------------------------------ the CLM notice / letter
    get caseId() {
        return (this.view && this.view.caseId) || this.recordId;
    }
    get clmKey() {
        return this.isLetterStep ? 'Termination_Letter' : 'Notice_Of_Termination';
    }
    get clmHeading() {
        return this.isLetterStep ? 'Generate the Letter of Termination' : 'Generate the Notice of Termination';
    }
    handleClmReady(event) {
        this.clmDgpId = event.detail.dgpId;
    }
    handleClmCleared() {
        this.clmDgpId = null;
    }
    handleRemarks(event) {
        this.remarks = event.target.value;
    }
    handleHoldReason(event) {
        this.holdReason = event.target.value;
    }

    // ------------------------------------------------------------------ doing it
    async handleConfirm() {
        if (!this.hasChoice) {
            this.showToast('Pick one', 'Choose whether to send it or hold it.', 'warning');
            return;
        }
        if (this.isHolding && (!this.holdReason || this.holdReason.trim().length < 3)) {
            this.showToast('A hold needs a reason',
                'Say why you are waiting, so whoever picks this up next knows.', 'warning');
            return;
        }
        if (this.isSending && !this.clmDgpId) {
            this.showToast('Generate it first',
                'Generate the ' + (this.isLetterStep ? 'Letter' : 'Notice') + ' and wait for its preview before sending.',
                'warning');
            return;
        }
        this.isSaving = true;
        try {
            if (this.isHolding) {
                await hold({ recordId: this.recordId, reason: this.holdReason });
                this.showToast('Held', 'Recorded. The step stays open, and the interest and the '
                    + 'clock carry on.', 'success');
            } else {
                await serve({ recordId: this.recordId, remarks: this.remarks, dgpId: this.clmDgpId });
                const panel = this.template.querySelector('c-case-clm-document');
                if (panel) {
                    panel.markUsed();
                }
                this.showToast('Sent', this.isNoticeStep
                    ? `The notice has gone. The customer has ${this.view.noticeWindowDays} days.`
                    : 'The sale is terminated and a Sale Order Cancellation ticket has been raised.',
                    'success');
            }
            await this.refreshRecord();
            this.dispatchEvent(new RefreshEvent());
            this.handleCancel();
        } catch (error) {
            this.showToast('That could not be done', this.messageOf(error), 'error');
            await this.loadEverything();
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
        return error?.body?.message || error?.message || 'Something went wrong.';
    }

    showToast(title, message, variant) {
        const mode = variant === 'success' ? 'dismissable' : 'sticky';
        this.dispatchEvent(new ShowToastEvent({ title, message, variant, mode }));
    }
}