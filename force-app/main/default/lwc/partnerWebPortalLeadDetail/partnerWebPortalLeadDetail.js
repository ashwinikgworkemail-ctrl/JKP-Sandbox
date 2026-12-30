import { LightningElement, api } from 'lwc';
import getLeadDetail from '@salesforce/apex/partnerWebPortalLeadController.getLeadDetail';

const LABELS = {
    TITLE: 'Lead Details',
    ASSIGNED: 'Assigned Project',
    MOBILE: 'Mobile Number',
    ACTIVITY: 'Activity Log',
    REMARKS: 'Partner Remarks',
    INTEREST: 'Property Interest',
    NO_REMARKS: 'The partner has not left any remarks on this lead.',
    NOT_FOUND: 'This lead is no longer available to you.',
    LOAD_ERROR: 'The lead could not be loaded right now. Please try again.'
};

function errorText(error, fallback) {
    return (error && error.body && error.body.message) || (error && error.message) || fallback;
}

// The Lead Details page of the Partner Portal (partnerWebPortalLeadController.getLeadDetail): everything shown comes
// from the lead itself. A lead that is not the team's is refused by the server, so one partner cannot open another's.
export default class PartnerWebPortalLeadDetail extends LightningElement {
    _leadId;
    @api
    get leadId() {
        return this._leadId;
    }
    set leadId(value) {
        this._leadId = value;
        if (value) {
            this.load();
        }
    }

    detail;
    loading = true;
    error;
    labels = LABELS;

    async load() {
        this.loading = true;
        this.error = undefined;
        try {
            this.detail = await getLeadDetail({ leadId: this._leadId });
            if (!this.detail) {
                this.error = LABELS.NOT_FOUND;
            }
        } catch (e) {
            this.error = errorText(e, LABELS.LOAD_ERROR);
        } finally {
            this.loading = false;
        }
    }

    get initials() {
        const name = (this.detail && this.detail.leadName) || '';
        return name
            .split(/\s+/)
            .filter(Boolean)
            .slice(0, 2)
            .map(part => part[0].toUpperCase())
            .join('');
    }

    get callHref() {
        const phone = this.detail && this.detail.mobile;
        return phone ? `tel:${phone.replace(/[^\d+]/g, '')}` : undefined;
    }

    get steps() {
        return ((this.detail && this.detail.activity) || []).map(step => ({
            ...step,
            key: step.label,
            dotClass: step.current ? 'dot dot_on' : step.done ? 'dot dot_done' : 'dot',
            labelClass: step.current || step.done ? 'step-label step-label_on' : 'step-label'
        }));
    }

    get hasRemarks() {
        return Boolean(this.detail && this.detail.remarks);
    }

    get showBody() {
        return !this.loading && !this.error && Boolean(this.detail);
    }

    handleBack() {
        this.dispatchEvent(new CustomEvent('back'));
    }
}