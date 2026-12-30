import { LightningElement, api, wire } from 'lwc';
import { refreshApex } from '@salesforce/apex';
import { NavigationMixin } from 'lightning/navigation';
import getMyTasks from '@salesforce/apex/MyQcTasksController.getMyTasks';

export default class MyQcTasks extends NavigationMixin(LightningElement) {

    @api recordId;
    @api cardTitle = 'My Tasks';
    @api showCompleted = false;

    tasks = [];
    errorMessage;
    isLoading = true;
    wiredResult;

    @wire(getMyTasks, { recordId: '$recordId' })
    wiredTasks(result) {
        this.wiredResult = result;
        const { data, error } = result;
        if (data) {
            this.tasks = data;
            this.errorMessage = undefined;
            this.isLoading = false;
        } else if (error) {
            this.tasks = [];
            this.errorMessage = error.body?.message || 'Unable to load your tasks.';
            this.isLoading = false;
        }
    }

    get visibleTasks() {
        const rows = this.showCompleted
            ? this.tasks
            : this.tasks.filter((t) => !t.isClosed);
        return rows.map((t) => ({
            ...t,
            rowClass: t.isOverdue ? 'task-row task-row_overdue' : 'task-row',
            dueClass: t.isOverdue ? 'task-due task-due_overdue' : 'task-due'
        }));
    }

    get hasTasks() {
        return this.visibleTasks.length > 0;
    }

    get countLabel() {
        const n = this.visibleTasks.length;
        return n === 1 ? '1 task' : `${n} tasks`;
    }

    get showEmpty() {
        return !this.isLoading && !this.errorMessage && this.visibleTasks.length === 0;
    }

    get emptyMessage() {
        return this.showCompleted
            ? 'Nothing on this record is assigned to you.'
            : 'You have no open tasks on this record.';
    }

    handleOpen(event) {
        const taskId = event.currentTarget.dataset.id;
        this[NavigationMixin.Navigate]({
            type: 'standard__recordPage',
            attributes: { recordId: taskId, objectApiName: 'Task', actionName: 'view' }
        });
    }

    handleRefresh() {
        this.isLoading = true;
        refreshApex(this.wiredResult).finally(() => {
            this.isLoading = false;
        });
    }
}