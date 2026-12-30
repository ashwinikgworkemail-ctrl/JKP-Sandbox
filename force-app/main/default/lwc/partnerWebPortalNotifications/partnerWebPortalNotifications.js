import { LightningElement, api } from 'lwc';
import getNotifications from '@salesforce/apex/PartnerPortalNotifier.getNotifications';
import markRead from '@salesforce/apex/PartnerPortalNotifier.markRead';

const LABELS = {
    TITLE: 'Notifications',
    NONE: 'No notifications right now.',
    LOAD_ERROR: 'Your notifications could not be loaded right now. Please try again.'
};

// Which notifications open which portal page, for the item's hint
const PAGE_LABELS = {
    leads: 'Leads',
    siteVisits: 'Site Visits',
    myTeam: 'My Team'
};

function errorText(error, fallback) {
    return (error && error.body && error.body.message) || (error && error.message) || fallback;
}

// The Partner Portal's notifications (PartnerPortalNotifier): the decisions the portal's own events produce, shown in
// the bell. Opening the bell counts as seeing them, so they are marked read at once and the bell's badge clears for
// good; the rows keep their unread mark while the popover stays open, so the partner can still tell which ones were
// new. Clicking one opens the page it is about. Fires "notificationchange" (bubbles, composed; detail: { count })
// whenever the unread count changes, which the shell adds to its bell badge, and "portalnavigate" (detail: { page })
// when an item is opened.
export default class PartnerWebPortalNotifications extends LightningElement {
    @api compact = false;

    notices;
    unreadCount = 0;
    loading = true;
    error;
    // The ones that were still unread when this popover opened: they keep their mark until it is closed
    seenIds = [];
    labels = { title: LABELS.TITLE, none: LABELS.NONE };

    _version;
    @api
    get version() {
        return this._version;
    }
    set version(value) {
        const changed = this._version !== undefined && value !== this._version;
        this._version = value;
        if (changed) {
            this.load();
        }
    }

    connectedCallback() {
        this.load();
    }

    async load() {
        this.loading = !this.notices;
        try {
            const result = await getNotifications();
            const unread = (result && result.items ? result.items : []).filter(item => item.unread).map(item => item.id);
            if (this.compact && unread.length) {
                // Seen: the badge must not come back on the next page load, so they are marked read now
                this.seenIds = this.seenIds.concat(unread);
                this.apply(await markRead({ notificationIds: unread }));
            } else {
                this.apply(result);
            }
            this.error = undefined;
        } catch (error) {
            this.error = errorText(error, LABELS.LOAD_ERROR);
        } finally {
            this.loading = false;
        }
    }

    apply(result) {
        this.notices = result && result.items ? result.items : [];
        this.unreadCount = result ? result.unreadCount || 0 : 0;
        this.dispatchEvent(
            new CustomEvent('notificationchange', { detail: { count: this.unreadCount }, bubbles: true, composed: true })
        );
    }

    get items() {
        return (this.notices || []).map(notice => ({
            ...notice,
            itemClass: notice.unread || this.seenIds.includes(notice.id) ? 'item item_unread' : 'item',
            pageLabel: notice.page ? PAGE_LABELS[notice.page] : null
        }));
    }

    get hasNotices() {
        return Boolean(this.notices) && this.notices.length > 0;
    }

    get sectionClass() {
        return this.compact ? 'notices notices_compact' : 'notices';
    }

    // The section shows only when there is something to show: in the bell the site visit reminders below it already
    // say when there is nothing at all
    get showSection() {
        return this.hasNotices || Boolean(this.error);
    }

    handleCloseError() {
        this.error = undefined;
    }

    // Opening a notification: the page it is about comes up. It is already read — the bell marked it so when it opened.
    handleOpen(event) {
        const id = event.currentTarget.dataset.id;
        const notice = (this.notices || []).find(item => item.id === id);
        if (notice && notice.page) {
            this.dispatchEvent(
                new CustomEvent('portalnavigate', { detail: { page: notice.page }, bubbles: true, composed: true })
            );
        }
    }
}