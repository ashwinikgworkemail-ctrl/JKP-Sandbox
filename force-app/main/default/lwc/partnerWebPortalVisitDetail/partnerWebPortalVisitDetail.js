import { LightningElement, api } from 'lwc';
import getVisitDetail from '@salesforce/apex/partnerWebPortalSiteVisit.getVisitDetail';
import cancelVisit from '@salesforce/apex/partnerWebPortalSiteVisit.cancelVisit';
import rescheduleVisit from '@salesforce/apex/partnerWebPortalSiteVisit.rescheduleVisit';

const LABELS = {
    TITLE: 'Visit Details',
    ACTIVITY: 'Activity Log',
    NOT_FOUND: 'This site visit is no longer available to you.',
    LOAD_ERROR: 'The site visit could not be loaded right now. Please try again.',
    CANCEL_VISIT: 'Cancel Visit',
    RESCHEDULE_VISIT: 'Reschedule Visit',
    CLOSE: 'Close',
    NEW_DATE: 'New Date',
    NEW_TIME: 'New Time',
    CANCEL_LEAD: 'The visit will be cancelled and your CP Executive told. You can request another visit for this customer afterwards.',
    RESCHEDULE_LEAD: 'Choose when the visit will take place instead. It stays approved, and your CP Executive is told of the new date.',
    CANCEL_REASON: 'Reason for Cancellation',
    RESCHEDULE_REASON: 'Reason for Rescheduling',
    CANCEL_PLACEHOLDER: 'The customer is travelling this week...',
    RESCHEDULE_PLACEHOLDER: 'The customer asked for a later slot...',
    REASON_NEEDED: 'Please say why.',
    DATE_NEEDED: 'Choose the new visit date.',
    TIME_NEEDED: 'Enter the new visit time.',
    SAVE_ERROR: 'The visit could not be updated right now. Please try again.'
};

const BANNER_MS = 7000;

function errorText(error, fallback) {
    return (error && error.body && error.body.message) || (error && error.message) || fallback;
}

// The Visit Details page of the Partner Portal (partnerWebPortalSiteVisit.getVisitDetail): the visit's status, who it
// is for, its project and when it was completed, with every Visit Status value in the activity log and the one the
// visit is on marked. A visit that is still to happen can be cancelled or moved from here, each with the partner's
// reason. A visit that is not the team's is refused by the server.
export default class PartnerWebPortalVisitDetail extends LightningElement {
    _visitId;
    @api
    get visitId() {
        return this._visitId;
    }
    set visitId(value) {
        this._visitId = value;
        if (value) {
            this.load();
        }
    }

    detail;
    loading = true;
    error;
    labels = LABELS;

    // Which of the two buttons the partner pressed: nothing, 'cancel' or 'reschedule'
    mode;
    reason = '';
    newDate = '';
    newTime = '';
    askError;
    saving = false;
    // What the page says once the visit has been cancelled or moved
    done;
    bannerTimer;

    disconnectedCallback() {
        if (this.bannerTimer) {
            window.clearTimeout(this.bannerTimer);
        }
    }

    async load() {
        this.loading = true;
        this.error = undefined;
        try {
            this.detail = await getVisitDetail({ visitId: this._visitId });
            if (!this.detail) {
                this.error = LABELS.NOT_FOUND;
            }
        } catch (e) {
            this.error = errorText(e, LABELS.LOAD_ERROR);
        } finally {
            this.loading = false;
        }
    }

    get steps() {
        return ((this.detail && this.detail.activity) || []).map(step => ({
            ...step,
            key: step.label,
            dotClass: step.current ? 'dot dot_on' : step.done ? 'dot dot_done' : 'dot',
            labelClass: step.current || step.done ? 'step-label step-label_on' : 'step-label'
        }));
    }

    get showBody() {
        return !this.loading && !this.error && Boolean(this.detail);
    }

    handleBack() {
        this.dispatchEvent(new CustomEvent('back'));
    }

    // ---------- cancel and reschedule ----------

    get isReschedule() {
        return this.mode === 'reschedule';
    }

    get askTitle() {
        return this.isReschedule ? LABELS.RESCHEDULE_VISIT : LABELS.CANCEL_VISIT;
    }

    get askLead() {
        return this.isReschedule ? LABELS.RESCHEDULE_LEAD : LABELS.CANCEL_LEAD;
    }

    get reasonLabel() {
        return this.isReschedule ? LABELS.RESCHEDULE_REASON : LABELS.CANCEL_REASON;
    }

    get reasonPlaceholder() {
        return this.isReschedule ? LABELS.RESCHEDULE_PLACEHOLDER : LABELS.CANCEL_PLACEHOLDER;
    }

    get confirmLabel() {
        return this.isReschedule ? LABELS.RESCHEDULE_VISIT : LABELS.CANCEL_VISIT;
    }

    // A visit can only be moved to today or later
    get today() {
        const now = new Date();
        return `${now.getFullYear()}-${String(now.getMonth() + 1).padStart(2, '0')}-${String(now.getDate()).padStart(2, '0')}`;
    }

    handleAskCancel() {
        this.openAsk('cancel');
    }

    handleAskReschedule() {
        this.openAsk('reschedule');
        // The form starts on the date and time the visit is on now
        this.newDate = (this.detail && this.detail.visitDate) || '';
        this.newTime = ((this.detail && this.detail.visitTime) || '').slice(0, 5);
    }

    openAsk(mode) {
        this.mode = mode;
        this.reason = '';
        this.askError = undefined;
        this.saving = false;
    }

    handleCloseAsk() {
        if (this.saving) {
            return;
        }
        this.mode = undefined;
    }

    handleReason(event) {
        this.reason = event.target.value || '';
    }

    handleNewDate(event) {
        this.newDate = event.target.value || '';
    }

    handleNewTime(event) {
        this.newTime = event.target.value || '';
    }

    async handleConfirm() {
        if (!this.reason.trim()) {
            this.askError = LABELS.REASON_NEEDED;
            return;
        }
        if (this.isReschedule && !this.newDate) {
            this.askError = LABELS.DATE_NEEDED;
            return;
        }
        if (this.isReschedule && !this.newTime) {
            this.askError = LABELS.TIME_NEEDED;
            return;
        }
        this.saving = true;
        this.askError = undefined;
        try {
            const message = this.isReschedule
                ? await rescheduleVisit({
                    visitId: this._visitId,
                    visitDate: this.newDate,
                    visitTime: this.newTime,
                    reason: this.reason.trim()
                })
                : await cancelVisit({ visitId: this._visitId, reason: this.reason.trim() });
            this.mode = undefined;
            this.showDone(message);
            // The page now shows the new status, date and activity log, and the table behind it the same
            await this.load();
            this.dispatchEvent(new CustomEvent('changed'));
        } catch (e) {
            this.askError = errorText(e, LABELS.SAVE_ERROR);
        } finally {
            this.saving = false;
        }
    }

    showDone(message) {
        this.done = message;
        if (this.bannerTimer) {
            window.clearTimeout(this.bannerTimer);
        }
        this.bannerTimer = window.setTimeout(() => {
            this.done = undefined;
        }, BANNER_MS);
    }
}