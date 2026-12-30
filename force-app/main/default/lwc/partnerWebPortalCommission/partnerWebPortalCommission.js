import { LightningElement, wire } from 'lwc';
import { refreshApex } from '@salesforce/apex';
import load from '@salesforce/apex/partnerWebPortalCommissionController.load';
import requestClaim from '@salesforce/apex/partnerWebPortalCommissionController.requestClaim';

// The wording on this page lives here, never in Custom Labels.
const TEXT = {
    loading: 'Loading your commission...',
    failed: 'Your commission could not be loaded. Please try again in a moment.',
    claimFailed: 'The claim could not be sent.',
    owed: 'Owed to you',
    paid: 'Paid to you'
};

// The colour for each status the record can carry. Rejected is the one word the page adds, for a
// commission Finance has sent back - on the record it is Eligible again, carrying its reason.
const BADGE_CLASS = {
    'Eligible': 'badge badge-yet',
    'Claimed': 'badge badge-submitted',
    'Approved': 'badge badge-approved',
    'Payment Released': 'badge badge-credited',
    'Rejected': 'badge badge-rejected',
    'Cancelled': 'badge',
    'Recoverable': 'badge badge-rejected'
};

export default class PartnerWebPortalCommission extends LightningElement {

    page;
    error;
    loading = true;
    expandedId = null;
    submittedId = null;
    busyId = null;
    problem;
    wired;

    @wire(load)
    wiredLoad(result) {
        this.wired = result;
        this.loading = false;
        if (result.data) {
            this.page = result.data;
            this.error = undefined;
        } else if (result.error) {
            this.error = TEXT.failed;
            this.page = undefined;
        }
    }

    get text() {
        return TEXT;
    }

    get available() {
        return this.page && this.page.available;
    }

    get message() {
        return this.error || (this.page ? this.page.message : null);
    }

    get hasRows() {
        return this.page && this.page.rows && this.page.rows.length > 0;
    }

    get rows() {
        if (!this.hasRows) {
            return [];
        }
        return this.page.rows.map((c) => {
            const expanded = c.id === this.expandedId;
            return {
                ...c,
                expanded,
                badgeClass: BADGE_CLASS[c.status] || 'badge',
                rowClass: expanded ? 'row expanded' : 'row',
                chevronClass: expanded ? 'chevron open' : 'chevron',
                busy: c.id === this.busyId,
                toggleLabel: (expanded ? 'Hide details for ' : 'Show details for ') + c.reference
            };
        });
    }

    get showSuccess() {
        return this.submittedId !== null;
    }

    handleToggle(event) {
        const id = event.currentTarget.dataset.id;
        this.expandedId = this.expandedId === id ? null : id;
    }

    async handleRequestClaim(event) {
        const id = event.currentTarget.dataset.id;
        this.busyId = id;
        this.problem = undefined;
        try {
            const result = await requestClaim({ claimId: id });
            if (result && result.ok) {
                this.submittedId = id;
                await refreshApex(this.wired);
            } else {
                this.problem = (result && result.message) || TEXT.claimFailed;
            }
        } catch (e) {
            this.problem = this.messageOf(e);
        } finally {
            this.busyId = null;
        }
    }

    messageOf(error) {
        const body = error && error.body;
        const found = (body && body.message)
            || (Array.isArray(body) && body[0] && body[0].message)
            || (error && error.message);
        return found || TEXT.claimFailed;
    }

    handleCloseSuccess() {
        this.submittedId = null;
    }
}