import { LightningElement, api } from 'lwc';
import getTeamMember from '@salesforce/apex/partnerWebPortalTeamMember.getTeamMember';

const LABELS = {
    BACK: 'Back',
    INCENTIVE: 'CURRENT INCENTIVE STATUS',
    BOOKINGS: 'BOOKINGS',
    PERFORMANCE: 'Project Performance',
    ACTIVITY: 'Recent Activity',
    NO_PROJECTS: 'No converted leads in any project yet.',
    NO_ACTIVITY: 'Nothing has happened on this executive\'s portal yet.',
    NOT_FOUND: 'This team member is no longer available to you.',
    LOAD_ERROR: 'The team member could not be loaded right now. Please try again.'
};

function errorText(error, fallback) {
    return (error && error.body && error.body.message) || (error && error.message) || fallback;
}

// The team member page of the Partner Portal (partnerWebPortalTeamMember.getTeamMember): one of the channel head's
// executives, with the leads they brought and how many converted, their site visits and bookings, their converted
// leads project by project, their latest portal notifications, and where they stand against the commission target of
// the projects they work in. A member of another team is refused by the server.
export default class PartnerWebPortalTeamMember extends LightningElement {
    _accountId;
    @api
    get accountId() {
        return this._accountId;
    }
    set accountId(value) {
        this._accountId = value;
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
            this.detail = await getTeamMember({ accountId: this._accountId });
            if (!this.detail) {
                this.error = LABELS.NOT_FOUND;
            }
        } catch (e) {
            this.error = errorText(e, LABELS.LOAD_ERROR);
        } finally {
            this.loading = false;
        }
    }

    get showBody() {
        return !this.loading && !this.error && Boolean(this.detail);
    }

    get hasPhoto() {
        return Boolean(this.detail && this.detail.photoUrl);
    }

    get avatarClass() {
        return `avatar ${(this.detail && this.detail.avatarColorClass) || 'avatar-blue'}`;
    }

    get kpis() {
        const d = this.detail || {};
        return [
            { key: 'leads', icon: 'utility:user', label: 'TOTAL LEADS', value: d.totalLeads },
            { key: 'converted', icon: 'utility:check', label: 'CONVERTED', value: d.converted },
            { key: 'visits', icon: 'utility:location', label: 'SITE VISITS', value: d.siteVisits },
            { key: 'bookings', icon: 'utility:task', label: 'TOTAL BOOKINGS', value: d.totalBookings }
        ].map(kpi => ({ ...kpi, value: Number(kpi.value) || 0 }));
    }

    get projects() {
        return ((this.detail && this.detail.projects) || []).map((row, index) => ({
            ...row,
            key: `${index}-${row.name}`,
            barStyle: `width: ${Math.max(Number(row.share) || 0, 2)}%`
        }));
    }

    get hasProjects() {
        return this.projects.length > 0;
    }

    get activity() {
        return (this.detail && this.detail.activity) || [];
    }

    get hasActivity() {
        return this.activity.length > 0;
    }

    get incentive() {
        return (this.detail && this.detail.incentive) || {};
    }

    get progressStyle() {
        return `width: ${Math.max(Number(this.incentive.progress) || 0, 0)}%`;
    }

    handleBack() {
        this.dispatchEvent(new CustomEvent('back'));
    }
}