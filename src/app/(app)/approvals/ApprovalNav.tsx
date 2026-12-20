import { Tabs } from '@/components/ui'
export function ApprovalNav({current}:{current:'requests'|'week'|'history'}) {
  return <Tabs current={current} items={[
    {key:'requests',label:'Requests',href:'/approvals'},
    {key:'week',label:'Weekly review',href:'/approvals/week'},
    {key:'history',label:'History',href:'/approvals/history'},
  ]}/>
}
