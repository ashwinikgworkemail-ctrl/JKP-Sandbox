import { LightningElement, api, wire } from 'lwc';
import { NavigationMixin } from 'lightning/navigation';
import { CurrentPageReference } from 'lightning/navigation';
import { subscribe, unsubscribe, MessageContext, APPLICATION_SCOPE} from 'lightning/messageService';
import { registerRefreshHandler, unregisterRefreshHandler} from 'lightning/refresh';
import getFreshPaymentSchedules from '@salesforce/apex/OpportunityPaymentScheduleController.getFreshPaymentSchedules';
import generateTrancheLetter from '@salesforce/apex/DocGenController.generateTrancheLetter';
 import saveSendInterest from '@salesforce/apex/DocGenController.saveSendInterest';

import getEligiblePaymentSchedules from '@salesforce/apex/OpportunityPaymentScheduleController.getEligiblePaymentSchedules';
import updateSendInterest from '@salesforce/apex/OpportunityPaymentScheduleController.updateSendInterest';
import getProjects from '@salesforce/apex/OpportunityPaymentScheduleController.getProjects';
import generateAndSend from '@salesforce/apex/DocGenBulk.generateAndSend';

import getPaymentScheduleMasters from '@salesforce/apex/OpportunityPaymentScheduleController.getPaymentScheduleMasters';
import { ShowToastEvent } from 'lightning/platformShowToastEvent';
import PAYMENT_SCHEDULE_REFRESH_CHANNEL from '@salesforce/messageChannel/PaymentScheduleRefresh__c';

export default class OpportunityPaymentScheduleList extends NavigationMixin( LightningElement) {
    @api recordId;
    messageContext;
    refreshSubscription;
    refreshHandlerId;
    windowRefreshHandler = () => this.handleRefresh();

    schedules = [];
    displayedSchedules = [];
    wireProjectId = null;
    wireMasterId = null; 
    error;
    isLoading = true;

    wiredScheduleResult;
    pendingPaginationInit = false;
    tabLoadStarted = false;
    selectedScheduleIds = [];
    isSubmitting = false;

    pageSize = 10;
    projectOptions = [ { label: 'All Projects', value: '' } ];
    selectedProjectId = '';
    masterOptions = [{ label: 'All Payment Schedule Masters', value: '' } ];
    selectedMasterId = '';

    @wire(MessageContext)
     messageContext;

    connectedCallback() {
     this.loadProjects();
     this.loadPaymentScheduleMasters(null);
     this.subscribeToRefresh();
     this.registerRefresh();
     window.addEventListener('paymentschedulerefresh', this.windowRefreshHandler);
    }

    disconnectedCallback() {
        this.unsubscribeFromRefresh();
        this.unregisterRefresh();
        window.removeEventListener('paymentschedulerefresh', this.windowRefreshHandler);
    }

    subscribeToRefresh() {
        if (this.refreshSubscription || !this.messageContext) {
            return;
        }

        this.refreshSubscription = subscribe(
            this.messageContext,
            PAYMENT_SCHEDULE_REFRESH_CHANNEL,
            () => this.handleRefresh(),
            { scope: APPLICATION_SCOPE }
        );
    }

    registerRefresh() {
        if (!this.refreshHandlerId) {
            this.refreshHandlerId = registerRefreshHandler(
                this,
                () => this.handleRefresh()
            );
        }
    }

    unregisterRefresh() {
        if (this.refreshHandlerId) {
            unregisterRefreshHandler(this.refreshHandlerId);
            this.refreshHandlerId = null;
        }
    }

    unsubscribeFromRefresh() {
        if (this.refreshSubscription) {
            unsubscribe(this.refreshSubscription);
            this.refreshSubscription = null;
        }
    }

   @wire(getEligiblePaymentSchedules, {
        opportunityId: '$recordId',
        projectId: '$selectedProjectId',
        paymentScheduleMasterId: '$selectedMasterId'
    })
    wiredSchedules(result) {
        this.wiredScheduleResult = result;

        if (result.data) {
            this.schedules = result.data.map(item => ({
                ...item,
                 opportunityUrl: '/' + item.OpportunityId,
                projectUrl: item.ProjectId ? '/' + item.ProjectId : null,
                unitUrl: item.UnitId ? '/' + item.UnitId : null,
                paymentScheduleUrl: '/' + item.Id
            }));

            this.error = undefined;
            this.isLoading = false;
            this.pendingPaginationInit = true;

        } else if (result.error) {
            this.error = result.error.body?.message ||
                'Unable to load Payment Schedules.';

            this.schedules = [];
            this.displayedSchedules = [];
            this.isLoading = false;
            this.pendingPaginationInit = false;
        }
    }

    renderedCallback() {
        this.subscribeToRefresh();

        if (!this.recordId && !this.tabLoadStarted) {
            this.tabLoadStarted = true;
            this.loadSchedulesForTab();
        }

        if (this.pendingPaginationInit) {
            const pagination = this.template.querySelector(
                'c-custom-pagination-comp'
            );

            if (pagination) {
                pagination.list = this.schedules;
                pagination.setPagination(this.pageSize);

                this.pendingPaginationInit = false;
            }
        }
    }
    async loadPaymentScheduleMasters(projectId) {
        try {
            const masters = await getPaymentScheduleMasters({
                projectId: projectId || null
            });

            this.masterOptions = [
                { label: 'All Payment Schedule Masters', value: '' },
                ...masters
            ];
        } catch (error) {
            this.error = error.body?.message ||
                'Unable to load Payment Schedule Masters.';
        }
    }
    async loadProjects() {
        try {
            const projects = await getProjects();

            this.projectOptions = [
                { label: 'All Projects', value: '' },
                ...projects
            ];
        } catch (error) {
            this.error = error.body?.message ||
                'Unable to load projects.';
        }
    }
    handleProjectChange(event) {
        this.selectedProjectId = event.detail.value;
        this.selectedMasterId = '';
        this.loadPaymentScheduleMasters(this.selectedProjectId);
        this.applyFilters();
    }

    handleMasterChange(event) {
        this.selectedMasterId = event.detail.value;
        this.applyFilters();
    }

    applyFilters() {
        this.selectedScheduleIds = [];
        this.displayedSchedules = [];
        this.wireProjectId = this.selectedProjectId || null;
        this.wireMasterId = this.selectedMasterId || null;

        if (!this.recordId) {
            this.loadSchedulesForTab();
        }
    }
    async loadSchedulesForTab() {
        this.isLoading = true;

        try {
           const schedules = await getEligiblePaymentSchedules({
                opportunityId: null,
                projectId: this.selectedProjectId || null,
                paymentScheduleMasterId: this.selectedMasterId || null
            });
            this.schedules = schedules.map(item => ({
                ...item,
                opportunityUrl: '/' + item.OpportunityId,
                projectUrl: item.ProjectId ? '/' + item.ProjectId : null,
                unitUrl: item.UnitId ? '/' + item.UnitId : null,
                paymentScheduleUrl: '/' + item.Id
            }));
            this.error = undefined;
            this.pendingPaginationInit = true;
        } catch (error) {
            this.error = error.body?.message ||
                'Unable to load Payment Schedules.';
            this.schedules = [];
            this.displayedSchedules = [];
        } finally {
            this.isLoading = false;
        }
    }
    get isAllSelected() {
        return this.schedules.length > 0 && this.schedules.every(item => this.selectedScheduleIds.includes(item.Id));
    }
    get isSendDisabled() {
        return this.selectedScheduleIds.length < 2; 
    }
    get tableRows() {
        const isBulkMode = this.selectedScheduleIds.length >= 2;
        const selectedIds = new Set(this.selectedScheduleIds);

        return this.displayedSchedules.map(item => ({
            ...item,
            disableGenerate:
                item.isGenerateDisabled ||
                (isBulkMode && selectedIds.has(item.Id))
        }));
    }
    // get isAllInterestSelected() {
    //     return this.displayedSchedules.length > 0 &&
    //         this.displayedSchedules.every(item => item.sendInterest === true);
    // }
    get isAllInterestSelected() {
        return this.schedules.length > 0 &&
            this.schedules.every(item => item.sendInterest === true);
    }
    get hasSchedules() {
        return this.schedules && this.schedules.length > 0;
    }
    get showEmptyMessage() {
        return !this.isLoading &&
            !this.error &&
            !this.hasSchedules;
    }
    handleRowSelection(event) {
        const scheduleId = event.target.dataset.id;
        const isChecked = event.target.checked;

        if (isChecked) {
            if (!this.selectedScheduleIds.includes(scheduleId)) {
                this.selectedScheduleIds = [
                    ...this.selectedScheduleIds,
                    scheduleId
                ];
            }
        } else {
            this.selectedScheduleIds = this.selectedScheduleIds.filter(id => id !== scheduleId);
        }
        this.displayedSchedules = this.displayedSchedules.map(item => ({
            ...item,
            isSelected: item.Id === scheduleId ? isChecked : item.isSelected
        }));
    }

    handlePageChanged(event) {
        const records = event.detail.recordToDisplay || [];
        const currentPage = parseInt(event.detail.curPage, 10) || 1;
        const latest = new Map(this.schedules.map(item => [item.Id, item]));

        this.displayedSchedules = records.map((item, index) => ({
            ...(latest.get(item.Id) || item), 
            serialNumber: (currentPage - 1) * this.pageSize + index + 1,
            isSelected: this.selectedScheduleIds.includes(item.Id)
        }));
    }

    handleViewLetter(event) {
        const opportunityId = this.recordId || event.currentTarget.dataset.opportunityId;
        const paymentScheduleId =event.currentTarget.dataset.scheduleId;
        const interestSelection = {};

        const selectedSchedule = this.schedules.find(
            item => item.Id === paymentScheduleId
        );

        if (selectedSchedule) {
            interestSelection[selectedSchedule.Id] =
                selectedSchedule.sendInterest === true;
        }

        this[NavigationMixin.Navigate]({
            type: 'standard__quickAction',
            attributes: {
                apiName: 'Opportunity.Tranche_Calling_Letter'
            },
            state: {
                recordId: opportunityId,
                c__paymentScheduleId: paymentScheduleId,
                c__interestSelection: JSON.stringify(interestSelection)
            }
        });
    }

    // async handleRefresh() {
    //     this.isLoading = true;
    //     try {
    //         const schedules = await getEligiblePaymentSchedules({
    //             opportunityId: this.recordId || null,
    //             projectId: this.selectedProjectId || null,
    //             paymentScheduleMasterId: this.selectedMasterId || null
    //         });

    //         this.schedules = schedules.map(item => ({
    //             ...item,
    //             opportunityUrl: '/' + item.OpportunityId,
    //             projectUrl: item.ProjectId ? '/' + item.ProjectId : null,
    //             unitUrl: item.UnitId ? '/' + item.UnitId : null,
    //             paymentScheduleUrl: '/' + item.Id
    //         }));
    //         this.selectedScheduleIds = [];
    //         this.error = undefined;
    //         this.pendingPaginationInit = true;
    //     } catch (error) {
    //         this.error = error.body?.message ||'Unable to refresh Payment Schedules.';
    //     } finally {
    //         this.isLoading = false;
    //     }
    // }
    async handleRefresh() {
    this.isLoading = true;
    try {
        const schedules = await getFreshPaymentSchedules({
            opportunityId: this.recordId || null,
            projectId: this.selectedProjectId || null,
            paymentScheduleMasterId: this.selectedMasterId || null
        });
        this.schedules = schedules.map(item => ({
            ...item,
            opportunityUrl: '/' + item.OpportunityId,
            projectUrl: item.ProjectId ? '/' + item.ProjectId : null,
            unitUrl: item.UnitId ? '/' + item.UnitId : null,
            paymentScheduleUrl: '/' + item.Id
        }));
        this.selectedScheduleIds = [];
        this.error = undefined;
        this.pendingPaginationInit = true;
    } catch (error) {
        this.error = error.body?.message || 'Unable to refresh Payment Schedules.';
    } finally {
        this.isLoading = false;
    }
}
    handleSelectAll(event) {
        const isChecked = event.target.checked;
        this.selectedScheduleIds = isChecked
            ? this.schedules.map(item => item.Id)
            : [];
        this.displayedSchedules = this.displayedSchedules.map(item => ({
            ...item,
            isSelected: isChecked
        }));
    }
    updateInterestUI(scheduleIds, isChecked) {
        const selectedIds = new Set(scheduleIds);

        this.schedules = this.schedules.map(item => ({
            ...item,
            sendInterest: selectedIds.has(item.Id)
                ? isChecked
                : item.sendInterest
        }));

        // Update currently displayed page
        this.displayedSchedules = this.displayedSchedules.map(item => ({
            ...item,
            sendInterest: selectedIds.has(item.Id)
                ? isChecked
                : item.sendInterest
        }));
    }
    handleSendInterestChange(event) {
        this.updateInterestUI([event.target.dataset.id], event.target.checked);
    }

    handleSelectAllInterest(event) {
        this.updateInterestUI(this.schedules.map(item => item.Id), event.target.checked);
    }

    // async handleSendInterestChange(event) {
    //     const scheduleId = event.target.dataset.id;
    //     const isChecked = event.target.checked;
    //     this.updateInterestUI([scheduleId], isChecked);
    //     await this.persistInterest([scheduleId], isChecked);
    // }

    // async handleSelectAllInterest(event) {
    //     const isChecked = event.target.checked;
    //     const ids = this.schedules.map(item => item.Id);
    //     this.updateInterestUI(ids, isChecked);
    //     await this.persistInterest(ids, isChecked);
    // }

    // async persistInterest(ids, isChecked) {
    //     try {
    //         await saveSendInterest({ scheduleIds: ids, sendInterest: isChecked });
    //     } catch (error) {
    //         this.updateInterestUI(ids, !isChecked);   // put the checkbox back
    //         this.dispatchEvent(new ShowToastEvent({
    //             title: 'Could not save',
    //             message: error.body?.message || error.message,
    //             variant: 'error'
    //         }));
    //     }
    // }
    // async handleSendTrancheLetters() {
    //     this.isSubmitting = true;
    //     const byOpportunity = {};
    //     this.schedules
    //         .filter(item => this.selectedScheduleIds.includes(item.Id))
    //         .forEach(item => {
    //             byOpportunity[item.OpportunityId] = byOpportunity[item.OpportunityId] || {};
    //             byOpportunity[item.OpportunityId][item.Id] = item.sendInterest === true;
    //         });

    //     const requests = Object.entries(byOpportunity).map(([recordId, selection]) => ({
    //         recordId,
    //         configKey: 'Tranche_Calling_Letter',
    //         interestSelectionJson: JSON.stringify(selection)
    //     }));

    //     try {
    //         await generateAndSend({ requestsJson: JSON.stringify(requests) });
    //         this.selectedScheduleIds = [];
    //         this.displayedSchedules = this.displayedSchedules.map(item => ({ ...item, isSelected: false }));
    //         this.dispatchEvent(new ShowToastEvent({
    //             title: 'Started',
    //             message: `${requests.length} letter(s) are being generated. You will get an email with the results.`,
    //             variant: 'success'
    //         }));
    //     } catch (error) {
    //         this.dispatchEvent(new ShowToastEvent({
    //             title: 'Could not start',
    //             message: error.body?.message || error.message,
    //             variant: 'error'
    //         }));
    //     } finally {
    //         this.isSubmitting = false;
    //     }
    // }
    async handleSendTrancheLetters() {
        this.isSubmitting = true;

        const requests = this.schedules
            .filter(item => this.selectedScheduleIds.includes(item.Id))
            .map(item => ({
                recordId: item.OpportunityId,
                configKey: 'Tranche_Calling_Letter',
                paymentScheduleId: item.Id,
                interestSelectionJson: JSON.stringify({ [item.Id]: item.sendInterest === true })
            }));

        try {
            await generateAndSend({ requestsJson: JSON.stringify(requests) });
            this.selectedScheduleIds = [];
            this.displayedSchedules = this.displayedSchedules.map(item => ({ ...item, isSelected: false }));
            this.dispatchEvent(new ShowToastEvent({
                title: 'Started',
                message: `${requests.length} letter(s) are being generated. You will get an email with the results.`,
                variant: 'success'
            }));
        } catch (error) {
            this.dispatchEvent(new ShowToastEvent({
                title: 'Could not start',
                message: error.body?.message || error.message,
                variant: 'error'
            }));
        } finally {
            this.isSubmitting = false;
        }
    }
    
}