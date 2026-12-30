import { LightningElement, api, wire } from 'lwc';
import { CurrentPageReference } from 'lightning/navigation';
import { ShowToastEvent } from 'lightning/platformShowToastEvent';
import { notifyRecordUpdateAvailable } from 'lightning/uiRecordApi';
import load from '@salesforce/apex/OpportunityTaskActionController.load';
import complete from '@salesforce/apex/OpportunityTaskActionController.complete';
import completeWithReceipt from '@salesforce/apex/OpportunityTaskActionController.completeWithReceipt';
import completeWithSigning from '@salesforce/apex/OpportunityTaskActionController.completeWithSigning';
import completeVerification from '@salesforce/apex/OpportunityTaskActionController.completeVerification';

/**
 * Next Action screen for the Opportunity sales-lane tasks without a screen of their own. What is
 * missing comes from OpportunitySalesFlow, and the save goes through the same trigger gates, so
 * this screen can never let through something a plain task edit would refuse.
 */
export default class OpportunityTaskAction extends LightningElement {
    @api recordId;
    /** The task the screen was opened from. Next Action hands over the booking (recordId); the task
     * comes from the page, so the step opened is the one clicked, not the earliest open one. */
    @api taskId;
    pageTaskId;

    tasks = [];
    selectedId;
    decision;
    reason;
    emailSent = false;
    returnedItems = [];
    loading = true;
    saving = false;
    errorMessage;

    /** SW 21 Compliance Check records Passed / Failed; the values stay Approved / Rejected for the engine. */
    get decisionOptions() {
        return this.isCompliance
            ? [{ label: 'Passed', value: 'Approved' }, { label: 'Failed', value: 'Rejected' }]
            : [{ label: 'Approved', value: 'Approved' }, { label: 'Rejected', value: 'Rejected' }];
    }
    get isCompliance() {
        return this.selected && this.selected.complianceCheck === true;
    }

    @wire(CurrentPageReference)
    pageRef(ref) {
        const pageRecordId = ref && ref.attributes && ref.attributes.recordId;
        if (pageRecordId && String(pageRecordId).startsWith('00T')) {
            this.pageTaskId = pageRecordId;
            if (!this.taskId && this.tasks.some((t) => t.id === pageRecordId)) {
                this.selectedId = pageRecordId;
            }
        }
    }

    connectedCallback() {
        this.refresh();
    }

    async refresh() {
        this.loading = true;
        this.errorMessage = undefined;
        try {
            this.tasks = (await load({ recordId: this.recordId })) || [];
            const stillThere = this.tasks.find((t) => t.id === this.selectedId);
            const openedFrom = this.tasks.find((t) => t.id === (this.taskId || this.pageTaskId));
            const first = this.tasks.length ? this.tasks[0].id : undefined;
            this.selectedId = stillThere ? stillThere.id : openedFrom ? openedFrom.id : first;
        } catch (e) {
            this.errorMessage = this.messageOf(e);
        } finally {
            this.loading = false;
        }
    }

    get busy() {
        return this.loading || this.saving;
    }
    get shellSubtitle() {
        return this.selected ? this.selected.subject : 'Booking step';
    }

    get noTasks() {
        return !this.loading && !this.errorMessage && this.tasks.length === 0;
    }
    /** The step list shows only when the screen cannot tell which step was clicked: opened from a task
     * (the page or the Next Action hand-over), it goes straight to that step. */
    get hasChoice() {
        return this.tasks.length > 1 && !this.openedFromTask;
    }
    get openedFromTask() {
        const clicked = this.taskId || this.pageTaskId;
        return !!clicked && this.tasks.some((t) => t.id === clicked);
    }
    get taskOptions() {
        return this.tasks.map((t) => ({
            label: t.subject + (t.mine ? ' (yours)' : ' - ' + (t.ownerName || '')),
            value: t.id
        }));
    }
    get selected() {
        return this.tasks.find((t) => t.id === this.selectedId);
    }
    get hasMissing() {
        return this.selected && this.selected.missing && this.selected.missing.length > 0;
    }
    get isDecision() {
        return this.selected && this.selected.kind === 'decision';
    }
    get reasonLabel() {
        return this.isCompliance
            ? 'Findings (required when the check fails)'
            : 'Decision Reason (name the document that is wrong or missing)';
    }
    get documentsHint() {
        return this.isCompliance
            ? 'The documents Customer Service approved. Check them and record the outcome below; nothing goes back to Sales from here.'
            : 'Items marked * are required. To reject, tick the items going back to Sales: their files stop counting until new ones are uploaded.';
    }
    /** Only Customer Service returns items to Sales (SW 20.5), never the compliance check. */
    get canReturn() {
        return this.isRejected && !this.isCompliance;
    }
    get isEmail() {
        return this.selected && this.selected.kind === 'email';
    }
    /** Follow-up Payment with no receipt yet: the receipt is recorded here, with the completion. */
    get needsReceipt() {
        return this.selected && this.selected.kind === 'receipt' && this.selected.receiptNeeded === true;
    }
    /** Verify Documents for SPA: the checklist CS checks, and on a rejection ticks what goes back (SW 20). */
    get hasDocuments() {
        return this.selected && Array.isArray(this.selected.documents) && this.selected.documents.length > 0;
    }
    get documentLists() {
        const returning = new Set(this.returnedItems);
        return (this.selected.documents || []).map((applicant) => ({
            ...applicant,
            items: (applicant.items || []).map((i) => ({
                ...i,
                label: i.name + (i.mandatory ? ' *' : i.oneOfLabel ? ` (* one of ${i.oneOfLabel})` : ''),
                // an either-of item is not needed once another of its group is in (NIC or Passport)
                status: i.present ? 'Collected' : i.returned ? 'Returned' : (i.oneOfLabel && i.oneOfMet) ? 'Not needed' : 'Missing',
                statusClass: (i.present || (i.oneOfLabel && i.oneOfMet && !i.returned)) ? 'doc-ok' : 'doc-missing',
                fileNames: (i.files || []).filter((f) => !f.returned).map((f) => f.name).join(', '),
                returning: returning.has(i.key)
            }))
        }));
    }
    handleReturnItem(event) {
        const key = event.target.dataset.key;
        const set = new Set(this.returnedItems);
        if (event.target.checked) {
            set.add(key);
        } else {
            set.delete(key);
        }
        this.returnedItems = [...set];
    }

    /** Schedule SPA Signing: the appointment is made here, with the completion (SW 26). */
    get isSigning() {
        return this.selected && this.selected.kind === 'signing';
    }
    get isRejected() {
        return this.decision === 'Rejected';
    }

    handleSelect(event) {
        this.selectedId = event.detail.value;
        this.decision = undefined;
        this.reason = undefined;
        this.emailSent = false;
        this.returnedItems = [];
    }
    handleDecision(event) {
        this.decision = event.detail.value;
    }
    handleReason(event) {
        this.reason = event.detail.value;
    }
    handleEmailSent(event) {
        this.emailSent = event.target.checked;
    }

    async handleComplete() {
        const formProblem = this.checkForm();
        if (formProblem) {
            this.toast('Not yet', formProblem, 'warning');
            return;
        }
        const receiptForm = this.needsReceipt ? this.template.querySelector('c-receipt-entry-form') : null;
        if (receiptForm && !receiptForm.validate()) {
            this.toast('Not yet', 'Fill in the receipt details marked required, and tick the confirmation.', 'warning');
            return;
        }
        const signingForm = this.isSigning ? this.template.querySelector('c-spa-signing-schedule') : null;
        if (signingForm && !signingForm.validate()) {
            this.toast('Not yet', 'Give the date, time and venue of the signing.', 'warning');
            return;
        }
        this.saving = true;
        try {
            if (signingForm) {
                const customerNote = await completeWithSigning({ taskId: this.selectedId, ...signingForm.values });
                this.toast('Done', 'The signing is scheduled and the invitees told. ' + this.selected.subject
                    + ' is completed.' + (customerNote ? ' ' + customerNote : ''), customerNote ? 'warning' : 'success');
            } else if (this.hasDocuments && this.isDecision) {
                await completeVerification({
                    taskId: this.selectedId,
                    decision: this.decision,
                    reason: this.reason,
                    returnedItems: this.canReturn ? this.returnedItems : []
                });
                this.toast('Done', this.selected.subject + ' is completed.', 'success');
            } else if (receiptForm) {
                await completeWithReceipt({ taskId: this.selectedId, ...receiptForm.receipt });
                this.toast('Done', 'The receipt is recorded and Finance has been asked to confirm it. '
                    + this.selected.subject + ' is completed.', 'success');
            } else {
                await complete({
                    taskId: this.selectedId,
                    decision: this.decision,
                    reason: this.reason,
                    emailSent: this.emailSent
                });
                this.toast('Done', this.selected.subject + ' is completed.', 'success');
            }
            await notifyRecordUpdateAvailable([{ recordId: this.recordId }, { recordId: this.selectedId }]);
            this.close();
        } catch (e) {
            this.toast('This step cannot be completed yet', this.messageOf(e), 'error');
        } finally {
            this.saving = false;
        }
    }

    checkForm() {
        if (this.isDecision) {
            if (!this.decision) {
                return 'Choose a Decision.';
            }
            if (this.decision === 'Rejected' && !(this.reason && this.reason.trim())) {
                return 'Give the reason, naming the document that is wrong or missing.';
            }
        }
        if (this.isEmail && !this.emailSent) {
            return 'Confirm the email has been sent to the customer.';
        }
        return null;
    }

    handleCancel() {
        this.close();
    }

    close() {
        this.dispatchEvent(new CustomEvent('close', { bubbles: true, composed: true }));
    }

    toast(title, message, variant) {
        this.dispatchEvent(new ShowToastEvent({ title, message, variant, mode: variant === 'error' ? 'sticky' : 'dismissible' }));
    }

    messageOf(e) {
        return (e && e.body && e.body.message) || (e && e.message) || 'Something went wrong.';
    }
}