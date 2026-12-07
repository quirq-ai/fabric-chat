package main

import (
	"encoding/base64"
	"fmt"
	"strings"
	"testing"
)

// What rules 2 added to rules 1: the rules say their own number, a company can say that one of its
// people has left, and the companies on a workspace can agree to add or remove a company.

func TestRulesSayTheirNumber(t *testing.T) {
	w := newWorld(t)
	out := w.must(w.as(alice, "", func(ctx ctxT) (string, error) { return chat.Rules(ctx) }))
	if out != `{"rules":2}` {
		t.Fatalf("unexpected answer: %s", out)
	}
}

func (w *world) remove(who, id string) (string, error) {
	return w.as(who, "", func(ctx ctxT) (string, error) { return chat.Remove(ctx, fmt.Sprintf(`{"id":%q}`, id)) })
}

func TestACompanySaysOneOfItsPeopleHasLeft(t *testing.T) {
	w := office(t)
	general := w.channel(alice, scopePublic, "general")
	w.post(arjun, scopePublic, general.ID, "Before I go.")

	// Only his own company can say it, and only about someone who is here.
	w.refuse("CHAT_NOT_YOURS")(w.remove(bob, arjun))
	w.refuse("CHAT_UNKNOWN_USER")(w.remove(alice, "nobody@AsterMSP"))
	w.refuse("CHAT_BAD_INPUT")(w.remove(alice, "not an id"))
	w.refuse("CHAT_NOT_JOINED")(w.remove("mallory@AsterMSP", arjun))

	left := decode[Profile](t, w.must(w.remove(alice, arjun)))
	if left.LeftAt == "" || left.LeftBy != alice || left.ID != arjun {
		t.Fatalf("the entry should say when he left and who said so: %+v", left)
	}
	w.refuse("CHAT_NO_CHANGE")(w.remove(alice, arjun))

	// He can write nothing more, cannot come back, and cannot be added to anything.
	w.refuse("CHAT_LEFT")(w.submit(arjun, scopePublic, chat.Post, fmt.Sprintf(`{"convId":%q,"text":"Still here?"}`, general.ID)))
	w.refuse("CHAT_LEFT")(w.as(arjun, "", func(ctx ctxT) (string, error) { return chat.Join(ctx, `{"name":"Arjun again"}`) }))
	w.refuse("CHAT_LEFT")(w.submit(alice, scopePublic, chat.CreateConversation, fmt.Sprintf(`{"kind":"channel","name":"plans","members":[%q]}`, arjun)))
	w.refuse("CHAT_LEFT")(w.remove(arjun, alice))

	// What he wrote stays, and so does his entry in the directory.
	all := decode[thread](t, w.must(w.read(bob, scopePublic, general.ID, "")))
	if len(all.Messages) != 1 || all.Messages[0].Text != "Before I go." || all.Messages[0].Author != arjun {
		t.Fatalf("his message should still be there: %+v", all.Messages)
	}
	people := decode[[]Profile](t, w.must(w.as(carol, "", func(ctx ctxT) (string, error) { return chat.Directory(ctx) })))
	gone := 0
	for _, p := range people {
		if p.LeftAt != "" {
			gone++
		}
	}
	if len(people) != 4 || gone != 1 {
		t.Fatalf("the directory should keep all four entries, one of them marked as left: %+v", people)
	}
}

var signed = base64.StdEncoding.EncodeToString([]byte("a signed change to the channel's rules"))

func (w *world) propose(who, details string) (string, error) {
	return w.as(who, "", func(ctx ctxT) (string, error) { return chat.Propose(ctx, details) })
}

func addCedar(update string) string {
	return fmt.Sprintf(`{"kind":"add","company":"dune.example","name":"Dune Freight","card":%q,"update":%q}`, `{"id":"dune.example","name":"Dune Freight"}`, update)
}

func TestCompaniesAgreeToAddACompany(t *testing.T) {
	w := office(t)
	open := decode[Proposal](t, w.must(w.propose(alice, addCedar(signed))))
	if open.Kind != "add" || open.Company != "dune.example" || open.Status != "open" || open.By != alice || !strings.HasPrefix(open.ID, "p-") {
		t.Fatalf("unexpected proposal: %+v", open)
	}
	if len(open.Approvals) != 1 || open.Approvals[0] != "AsterMSP" {
		t.Fatalf("the proposer's company should count as the first to agree: %+v", open.Approvals)
	}

	// One open proposal about a company at a time, and only from someone who is here.
	w.refuse("CHAT_NAME_TAKEN")(w.propose(bob, addCedar(signed)))
	w.refuse("CHAT_NOT_JOINED")(w.propose("mallory@CedarMSP", strings.Replace(addCedar(signed), "dune.example", "elm.example", -1)))

	approve := func(who, id, update string) (string, error) {
		return w.as(who, "", func(ctx ctxT) (string, error) { return chat.Approve(ctx, fmt.Sprintf(`{"id":%q,"update":%q}`, id, update)) })
	}
	more := base64.StdEncoding.EncodeToString([]byte("the same change with one more signature"))
	w.refuse("CHAT_NO_CHANGE")(approve(arjun, open.ID, more))
	w.refuse("CHAT_BAD_INPUT")(approve(bob, open.ID, "not base64 !"))
	w.refuse("CHAT_NOT_FOUND")(approve(bob, "p-0000000000000000", more))
	agreed := decode[Proposal](t, w.must(approve(bob, open.ID, more)))
	if len(agreed.Approvals) != 2 || agreed.Approvals[1] != "BirchMSP" || agreed.Update != more {
		t.Fatalf("Birch's agreement should be recorded with the newer change: %+v", agreed)
	}

	closeIt := func(who, id, outcome string) (string, error) {
		return w.as(who, "", func(ctx ctxT) (string, error) { return chat.Close(ctx, fmt.Sprintf(`{"id":%q,"outcome":%q}`, id, outcome)) })
	}
	// Only the company that proposed can withdraw. Anyone here can note that it took effect.
	w.refuse("CHAT_NOT_YOURS")(closeIt(bob, open.ID, "withdrawn"))
	w.refuse("CHAT_BAD_INPUT")(closeIt(bob, open.ID, "forgotten"))
	done := decode[Proposal](t, w.must(closeIt(carol, open.ID, "done")))
	if done.Status != "done" || done.ClosedAt == "" {
		t.Fatalf("the proposal should be closed: %+v", done)
	}
	w.refuse("CHAT_NO_CHANGE")(closeIt(alice, open.ID, "withdrawn"))
	w.refuse("CHAT_GONE")(approve(carol, open.ID, more))

	// With that one closed, the same company can be the subject of another.
	again := decode[Proposal](t, w.must(w.propose(bob, fmt.Sprintf(`{"kind":"remove","company":"dune.example","name":"Dune Freight","update":%q}`, signed))))
	w.must(closeIt(bob, again.ID, "withdrawn"))

	list := decode[[]Proposal](t, w.must(w.as(carol, "", func(ctx ctxT) (string, error) { return chat.Proposals(ctx) })))
	if len(list) != 2 || list[0].ID != open.ID || list[1].Kind != "remove" || list[1].Status != "withdrawn" {
		t.Fatalf("both proposals should be listed, oldest first: %+v", list)
	}
}

func TestAProposalIsChecked(t *testing.T) {
	w := office(t)
	w.refuse("CHAT_BAD_INPUT")(w.propose(alice, `{"kind":"rename","company":"dune.example","name":"Dune","update":"`+signed+`"}`))
	w.refuse("CHAT_BAD_INPUT")(w.propose(alice, `{"kind":"add","company":"dune.example","name":"Dune","update":"`+signed+`"}`))
	w.refuse("CHAT_BAD_INPUT")(w.propose(alice, fmt.Sprintf(`{"kind":"add","company":"dune.example","name":"Dune","card":%q,"update":%q}`, `{"id":"other.example"}`, signed)))
	w.refuse("CHAT_BAD_INPUT")(w.propose(alice, fmt.Sprintf(`{"kind":"remove","company":"dune.example","name":"Dune","card":%q,"update":%q}`, `{"id":"dune.example"}`, signed)))
	w.refuse("CHAT_BAD_INPUT")(w.propose(alice, `{"kind":"remove","company":"dune.example","name":"Dune","update":""}`))
	w.refuse("CHAT_BAD_INPUT")(w.propose(alice, `{"kind":"remove","company":"dune.example","name":"   ","update":"`+signed+`"}`))
	w.refuse("CHAT_BAD_INPUT")(w.propose(alice, `{"kind":"remove","company":"not a company","name":"Dune","update":"`+signed+`"}`))
}
