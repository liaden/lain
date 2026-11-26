#!/usr/bin/env ruby
# frozen_string_literal: true

# Lists the cards of the sandbox-first plan that can start now, so the main
# session never reads every card file to find them.
#
#   ready.rb                       ready cards, longest remaining chain first
#   ready.rb --blocked             what each waiting card still needs
#   ready.rb --stage 2a            either listing, for 1 stage only
#   ready.rb --log PATH            read events from PATH as well as the plan's Execution log
#
# Events are lines `<time> | <id> | <event> | <note>`. `landed` (a card) and
# `passed` (a QA gate) finish an id; `started` puts it in flight; `blocked`
# takes it out of flight so it is listed again. An F-card a QA gate found is
# added with `<time> | F3 | added | after Q1; files a.rb b.rb` and the gate then
# waits on it.

require "json"
require "set"

dir = File.expand_path(__dir__)
args = ARGV.dup
flag = ->(name) { (i = args.index(name)) && args.delete_at(i + 1).tap { args.delete_at(i) } }
stage = flag.("--stage")
extra_log = flag.("--log")
blocked_view = args.delete("--blocked")

plan = File.read(File.join(dir, "..", "sandbox-first-boundary.md"))
log = plan[/^## Execution log\n(.*)/m, 1].to_s + (extra_log ? File.read(extra_log) : "")
events = log.scan(/\|\s*([TQF]\d+)\s*\|\s*(\w+)\s*\|([^\n]*)/)

graph = JSON.parse(File.read(File.join(dir, "graph.json")))
events.select { |_, event, _| event == "added" }.each do |id, _, note|
  gate = note[/after\s+(Q\d+)/, 1]
  graph << { "id" => id, "title" => note.strip, "stage" => "fix", "risk" => "medium",
             "card_file" => "the stage's card file", "depends_on" => [], "files" => note[/files\s+(.*)/, 1].to_s.split }
  graph.find { |card| card["id"] == gate }&.fetch("depends_on")&.push(id)
end

done = Set.new
in_flight = Set.new
events.each do |id, event, _|
  case event
  when "landed", "passed" then done << id
                               in_flight.delete(id)
  when "started" then in_flight << id
  when "blocked" then in_flight.delete(id)
  end
end

children = Hash.new { |hash, id| hash[id] = [] }
graph.each { |card| card.fetch("depends_on").each { |dep| children[dep] << card.fetch("id") } }
reach = Hash.new { |hash, id| hash[id] = 1 + children[id].map { |kid| hash[kid] }.max.to_i }

waiting = graph.reject { |card| done.include?(card["id"]) || in_flight.include?(card["id"]) }
waiting.select! { |card| card["stage"] == stage } if stage
ready, blocked = waiting.partition { |card| card.fetch("depends_on").all? { |dep| done.include?(dep) } }

if blocked_view
  blocked.each do |card|
    puts format("%-5s waits on %s", card["id"], card.fetch("depends_on").reject { |dep| done.include?(dep) }.join(" "))
  end
else
  ready.sort_by { |card| -reach[card["id"]] }.each do |card|
    puts format("%-5s %-6s %-4s chain %2d  %s  (%s)", card["id"], card["risk"], card["stage"], reach[card["id"]],
                card["title"], card["card_file"])
  end
  puts "#{done.size} done, #{in_flight.size} in flight, #{ready.size} ready, #{blocked.size} blocked"
end
