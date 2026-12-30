import { LightningElement, api, wire } from 'lwc';
import load from '@salesforce/apex/CaseDoaGuideController.load';

// The Deed of Assignment panel on a case: where it has got to, who it is with, and what happens next.
// Everything is read from the case's own tasks and folders, so it can never disagree with the record.
export default class CaseDoaGuide extends LightningElement {
    @api recordId;
    view;
    loadError;

    @wire(load, { recordId: '$recordId' })
    wired({ data, error }) {
        if (data) {
            this.view = data;
            this.loadError = undefined;
        } else if (error) {
            this.view = undefined;
            this.loadError = (error && error.body && error.body.message) || 'This panel could not be loaded.';
        }
    }

    get applies() {
        return !!this.view && this.view.applies;
    }

    /**
     * What to do at the step this ticket is on, written for ITS sub type. The ** markers the Apex
     * uses for emphasis are stripped rather than turned into markup: a plain sentence that renders
     * beats a styled one that might not.
     */
    get guidance() {
        return ((this.view && this.view.guidance) || []).map((line, index) => ({
            key: `g${index}`,
            text: String(line).split('**').join('')
        }));
    }

    get hasGuidance() {
        return this.guidance.length > 0;
    }

    get steps() {
        return (this.view ? this.view.steps : []).map((step, index) => ({
            ...step,
            key: `${index}-${step.label}`,
            number: index + 1,
            isDone: step.state === 'done',
            isCurrent: step.state === 'current',
            rowClass: `step step_${step.state}`,
            // A step shows its owner only once there is a task to own it
            detail: [step.owner, step.due ? `due ${step.due}` : null].filter(Boolean).join(' \u00b7 ')
        }));
    }

    /** The banner takes its colour from how the case is going, not just what stage it is at. */
    get bannerClass() {
        if (this.showRejection) {
            return 'banner banner_bad';
        }
        if (this.view && this.view.approvalStatus === 'Approved') {
            return 'banner banner_ok';
        }
        if (this.view && this.view.approvalStatus === 'Pending') {
            return 'banner banner_wait';
        }
        return 'banner banner_go';
    }

    get bannerIcon() {
        if (this.showRejection) {
            return 'utility:warning';
        }
        if (this.view && this.view.approvalStatus === 'Approved') {
            return 'utility:success';
        }
        if (this.view && this.view.approvalStatus === 'Pending') {
            return 'utility:clock';
        }
        return 'utility:right';
    }

    get documentsLabel() {
        if (!this.view || !this.view.foldersTotal) {
            return 'Folders appear here once the case has a document checklist.';
        }
        if (this.documentsComplete) {
            return 'Every folder has a file in it.';
        }
        const left = this.view.foldersTotal - this.view.foldersFilled;
        return `${left} ${left === 1 ? 'folder is' : 'folders are'} still empty.`;
    }

    /** "4 / 10", or a dash before the checklist exists. */
    get documentsCount() {
        if (!this.view || !this.view.foldersTotal) {
            return '--';
        }
        return `${this.view.foldersFilled} / ${this.view.foldersTotal}`;
    }

    get documentsComplete() {
        return !!this.view && this.view.foldersTotal > 0 && this.view.foldersFilled === this.view.foldersTotal;
    }

    get docsCountClass() {
        return this.documentsComplete ? 'docs-count docs-count_ok' : 'docs-count';
    }

    get progressPercent() {
        const total = this.view && this.view.foldersTotal ? this.view.foldersTotal : 0;
        const filled = this.view && this.view.foldersFilled ? this.view.foldersFilled : 0;
        return total ? Math.round((filled / total) * 100) : 0;
    }

    get progressStyle() {
        return `width: ${this.progressPercent}%`;
    }

    get barFillClass() {
        return this.documentsComplete ? 'bar-fill bar-fill_ok' : 'bar-fill';
    }

    get approvalClass() {
        const status = this.view && this.view.approvalStatus;
        if (status === 'Approved') return 'pill pill_ok';
        if (status === 'Rejected') return 'pill pill_bad';
        if (status === 'Pending') return 'pill pill_wait';
        return 'pill';
    }

    get approvalLabel() {
        return (this.view && this.view.approvalStatus) || 'Not submitted';
    }

    get showRejection() {
        return !!this.view && !!this.view.rejectionComments;
    }
}