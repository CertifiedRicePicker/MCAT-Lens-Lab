import LensCore
import Foundation
print("MCAT Lens — synthetic proof of concept (NOT personal data)")
let before=Counts(702,1000)!, after=Counts(764,1000)!
print(String(format:"Practice accuracy: %.1f%% → %.1f%% (%+.1f percentage points)",before.rate!*100,after.rate!*100,percentagePointChange(previous:before,current:after)!))
print("Suggested intervention:", intervention(recall:Counts(470,500)!,practice:Counts(26,50)!).rawValue)
let exams=[Exam(id:"FL1",day:80,sections:[129,128,129,130],official:true,firstAttempt:true,standardConditions:true),Exam(id:"FL2",day:87,sections:[130,129,130,131],official:true,firstAttempt:true,standardConditions:true)]
if let b=benchmark(exams,asOf:90) { print("Recent official exam benchmark:",b.median,"Observed range:",b.observedRange,"(not a prediction interval)") }
let tasks=[Task(id:"Kaplan circuits",minutes:120,earliest:0,deadline:3,priority:2),Task(id:"Practice",minutes:100,earliest:0,deadline:4,priority:3),Task(id:"Remediation",minutes:60,earliest:0,deadline:4,priority:4)]
let days=(0..<5).map { Day(index:$0,capacity:150,reserved:$0 == 1 ? 0 : 60,rest:$0 == 1) }
let result=try plan(days:days,tasks:tasks)
for d in result.allocations { print("Day \(d.day): \(d.task) — \(d.minutes)m") }
for x in result.unplaced { print("Unplaced: \(x.task), \(x.minutes)m") }
for w in result.warnings { print("Warning:",w) }
