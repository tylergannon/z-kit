<svelte:options customRenderer="./host.mjs" />
<script>
let tasks = $state([{id:10,title:"Pick pears"},{id:20,title:"Wash apples"},{id:30,title:"Slice peaches"}]);
export function swap(){tasks=[tasks[1],tasks[0],tasks[2]]}
export function replace(){tasks[1]={id:20,title:"New apples"}}
export function get(){return tasks.map(t=>t.title)}
</script>
<column>{#each tasks as task (task.id)}<row><textfield value={task.title} onedit={(value)=>task.title=value}/><label>{task.title}</label></row>{/each}</column>
