({
    init: function (component) {
        var ref = component.get('v.pageReference');
        var state = ref && ref.state;
        if (state && state.c__recordId) {
            component.set('v.recordId', state.c__recordId);
        }
        if (state && state.c__taskId) {
            component.set('v.taskId', state.c__taskId);
        }
    },
})