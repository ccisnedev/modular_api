# GraphQL versus REST in an API framework when AI agents write almost all the code

## Abstract

This report investigates whether the classic advantages of GraphQL over REST are still relevant for `modular_api` when AI agents write more than 99 % of the code and creating an endpoint costs almost nothing. A five-stage protocol was applied to primary sources (OWASP, graphql.org, MCP and Anthropic documentation), surveys (Postman) and practitioner essays, with vendor bias made explicit (Apollo, WunderGraph, ChilliCream, Hasura). Main conclusions: (1) the "frontend autonomy" advantage loses almost all of its weight when the marginal cost of an endpoint tends to zero, although it does not disappear entirely (the remaining cost is review, contract and maintenance, not writing); (2) the advantages that survive are the typed contract with introspection and per-field schema evolution, and both can be obtained with OpenAPI plus codegen at a smaller attack surface; (3) the costs of GraphQL (query-based DoS, per-field authorization, N+1) do not go down with AI and increase if the schema is generated directly from tables; (4) for agents as consumers, the available evidence is weak and mostly from vendors; Anthropic's guidance favors small, task-oriented tools over wrappers of the whole API; (5) recommendation: freeze the GraphQL runtime in the core (no new investment), with a plan to extract it into an optional package if a real consumer appears. Overall confidence: medium.

## Research Question

What real advantages does GraphQL have over REST for an API framework, and do they remain advantages when AI agents write more than 99 % of the code (an agent can create a new REST endpoint or use case at almost zero cost)?

Sub-questions: (a) classic advantages; (b) costs, in particular GraphQL auto-generated over tables versus domain use cases; (c) industry evidence 2023-2026; (d) the AI-agent angle; (e) recommendation for a project maintained by a single person.

## Scope and Constraints

- Context: `modular_api` (Dart, TypeScript, Python), REST use cases with typed DTOs and automatic OpenAPI, plus an optional read-only GraphQL runtime generated from a catalog (SQL Server and PostgreSQL), with depth, complexity and pagination limits and introspection disabled by default. The GraphQL runtime is experimental and its current use is minimal.
- In scope: general advantages and costs of GraphQL, 2023-2026 evidence, use by AI agents, product decision.
- Out of scope: measured performance of the project's own runtime, own benchmarks, review of the repository code, detailed comparison of GraphQL server libraries, subscriptions and mutations (the runtime is read-only).
- Constraints: web-only research, cutoff date 2026-11-28. Claims are attributed to the source; facts are separated from interpretations.
- Success criteria of the research: every conclusion backed by attributed evidence, vendor biases flagged, a confidence level per conclusion, and explicit criteria that would change the decision.

## Method (Staged Protocol)

The protocol was followed in order: Stage 1 problem framing; Stage 2 discovery of diverse sources (official specifications and documentation, OWASP, surveys, practitioner essays, vendor blogs); Stage 3 triage scored for relevance, credibility, recency and evidence type; Stage 4 extraction of claims with attribution, separating fact from interpretation; Stage 5 synthesis, agreements and conflicts, confidence and limits. Web searches and page retrieval were used; several pages were read in full and others only through search results (flagged in Limitations). Verbatim quotes are limited to fewer than 15 words.

## Findings by Stage

### Stage 1 - Problem Framing

**Normalized question.** The value of GraphQL as a read surface in an API framework, evaluated when (i) the cost of writing and maintaining a new endpoint is almost zero and (ii) consumers can be humans (frontends) or agents (MCP, tool use).

**Maintainer's stated rationale.** (1) GraphQL gives order and structure; (2) the frontend can evolve its reads without permanent changes in the backend. Point (2) is the hypothesis under test.

**Operational hypotheses.**
- H1: frontend autonomy is the advantage most dependent on the human cost of writing endpoints and is eroded by agents.
- H2: the security and operational costs of GraphQL are independent of who writes the code.
- H3: a typed, introspectable schema is useful to agents, but the optimal shape for agents is narrow, per-task tools.
- H4: without a real consumer, keeping the runtime in the core is cost without return.

**Success.** Answers with evidence, explicit biases and criteria for reversing the decision.

### Stage 2 - Source Discovery

The following sources were identified (key, type, author, date):

| Key | Title | Type | Author/Organization | Date |
|---|---|---|---|---|
| owaspgqlcheat | GraphQL Cheat Sheet | Security guide | OWASP Cheat Sheet Series | current (undated page) |
| owaspwstggql | Testing GraphQL (WSTG) | Testing guide | OWASP | current (search result only) |
| owaspapi2023bopla | API3:2023 Broken Object Property Level Authorization | Risk standard | OWASP API Security | 2023 |
| graphqlorgsecurity | GraphQL Security | Official documentation | GraphQL Foundation | current |
| graphqlorgbp | GraphQL Best Practices | Official documentation | GraphQL Foundation | current |
| bessey2024over | Why, after 6 years, I'm over GraphQL | Practitioner essay | Matt Bessey | 2024-05-24 |
| willison2024 | Link blog on Bessey's essay | Commentary | Simon Willison | 2024-05-30 (search only) |
| wundergraph2024wrong | I was wrong about GraphQL | Vendor essay | Jens Neuse (WunderGraph) | 2024-12-03, upd. 2026-05 |
| brandur2018graphql | Why GraphQL (with 2025 update) | Practitioner essay | Brandur Leach | 2018-06-08, upd. 2025-08-03 |
| postman2025 | 2025 State of the API Report | Survey | Postman | 2025-10 |
| postman2023 | State of the API 2023 | Survey | Postman | 2023 (figure via search only) |
| anthropic2025tools | Writing effective tools for agents | Engineering guide | Ken Aizawa and colleagues, Anthropic | 2025-09-11 |
| mcpspec | MCP specification, Tools | Specification | Model Context Protocol | versions 2025-06-18 to 2026-07-28 (search only) |
| apollo2025ops | Every Token Counts: efficient AI agents with GraphQL and Apollo MCP Server | Vendor blog | Matt Hawkins (Apollo) | 2025-06-24 |
| apollo2025schema | Smart schema discovery in Apollo MCP Server | Vendor blog | Dale Seo (Apollo) | 2025-09-17 |
| apollocomm2025 | Large Tool Contexts from Apollo MCP Server? | Community forum | Anonymous user | undated (search only) |
| chillicream2026 | Semantic Introspection | Vendor blog | Pascal Senn (ChilliCream) | 2026-04-22 |
| wundergraph2026agents | GraphQL Is the API Layer AI Agents Actually Need | Vendor blog | Jens Neuse (WunderGraph) | 2026-03-20, upd. 2026-09 |
| thoughtworks2025radar | GraphQL as data access pattern for LLMs | Technology Radar (Assess) | Thoughtworks | 2025-11-05 |
| hasuradocs | Hasura permissions | Vendor documentation | Hasura | current |
| postgraphilesec | PostGraphile security / best practices | Vendor documentation | Graphile | current (search only) |
| infoqnetflix | Federated GraphQL platform at Netflix | Talk/article | InfoQ | 2020-2022 (search only) |
| gartnerviaapollo | Gartner prediction on federation (30 % by 2027) | Second-hand data | Gartner cited by Apollo | 2024-2025 (search only) |

The CEUR-WS Vol-4260 paper07 (a possible comparison of GraphQL for LLMs) was also attempted, but the PDF could not be read; it was discarded (see Limitations). State of JS data on GraphQL or tRPC could not be obtained.

### Stage 3 - Source Triage

Scale 1-5 (R relevance, C credibility, T recency, E strength of evidence type). Decision: used, used with caution, or discarded.

| Key | R | C | T | E | Decision and reason |
|---|---|---|---|---|---|
| owaspgqlcheat | 5 | 5 | 4 | 4 | Used. Authoritative source for DoS, authorization and introspection mitigations. |
| owaspwstggql | 4 | 5 | 4 | 3 | Used with caution: read only through a search summary. |
| owaspapi2023bopla | 5 | 5 | 4 | 4 | Used. Basis of the risk of exposing properties of a model. |
| graphqlorgsecurity | 5 | 4 | 4 | 4 | Used. The standard's own foundation; not neutral in its favor, but it admits the risks. |
| graphqlorgbp | 3 | 4 | 4 | 3 | Used, index page with one-line summaries. |
| bessey2024over | 5 | 3 | 3 | 3 | Used. Practitioner experience, not a study; widely cited. |
| willison2024 | 2 | 4 | 3 | 1 | Reception context only; not cited as evidence. |
| wundergraph2024wrong | 4 | 2 | 4 | 2 | Used with caution. Bias: sells Cosmo (federation). Valuable because the vendor concedes limits. |
| brandur2018graphql | 4 | 4 | 3 | 2 | Used. Defense of GraphQL by a practitioner with no product to sell, with a 2025 nuance. |
| postman2025 | 4 | 3 | 5 | 3 | Used with caution. Self-selected sample of Postman users; bias toward API developers. |
| postman2023 | 2 | 3 | 2 | 2 | Comparison point only; figure read in a search summary. |
| anthropic2025tools | 5 | 4 | 5 | 3 | Used. Primary source on tool design; not a controlled study on GraphQL. |
| mcpspec | 3 | 5 | 5 | 3 | Used with caution: read through a search summary. |
| apollo2025ops | 4 | 2 | 4 | 2 | Used with caution. Bias: Apollo sells GraphOS and MCP Server. No security analysis. |
| apollo2025schema | 4 | 2 | 4 | 2 | Used with caution. No methodology; the figures are internally loose. |
| apollocomm2025 | 3 | 2 | 4 | 1 | Anecdote from one user; only illustrates the cost of tool definitions. |
| chillicream2026 | 4 | 2 | 5 | 2 | Used with caution. Experiment without method, vendor with an interest. |
| wundergraph2026agents | 4 | 1 | 5 | 1 | Used only as a statement of vendor position; no independent data. |
| thoughtworks2025radar | 4 | 4 | 5 | 3 | Used. "Assess" ring: that is, not yet recommended as an established practice. |
| hasuradocs | 3 | 3 | 4 | 3 | Used to describe the permission model by role, table and operation. |
| postgraphilesec | 3 | 3 | 4 | 3 | Used with caution (search summary). |
| infoqnetflix | 3 | 4 | 2 | 3 | Used with caution for the large-scale federation case. |
| gartnerviaapollo | 2 | 2 | 4 | 1 | Discarded as evidence: second-hand figure relayed by a vendor, original report not found. |
| DEV Community articles with "State of TypeScript/JS" figures on tRPC | 2 | 1 | 4 | 1 | Discarded: unverifiable figures and obvious errors (nonexistent versions). |
| Cosmic, Hygraph, itechguides, Medium/DZone on "REST vs GraphQL for agents" | 2 | 1 | 4 | 1 | Discarded as evidence (opposing biases and no data); used only to note that there is no consensus. |
| CEUR-WS Vol-4260 paper07 | ? | ? | 5 | ? | Not assessable: PDF unreadable on retrieval. |

Biases flagged: Apollo, WunderGraph, ChilliCream and Hygraph sell GraphQL infrastructure; Cosmic and Hasura/PostGraphile have their own interests (Hasura and PostGraphile sell or promote generation from the database). Postman sells API tooling.

### Stage 4 - Evidence Extraction

**4.1 Classic advantages of GraphQL**

- Explicit field selection. Fact (attributed): the client names every field, with no wildcard, which reduces payload and lets the provider observe which fields are used [@brandur2018graphql]. Interpretation: this is the basis of versionless evolution.
- Versionless evolution. The official documentation describes designing and evolving the schema "without versions" [@graphqlorgbp]. Brandur argues that with REST the provider must assume every field is in use, whereas with GraphQL one can deprecate, measure and retire [@brandur2018graphql]. Nuance: Bessey claims that GraphQL discourages breaking changes without giving tools to manage them [@bessey2024over]. Brandur, in his 2025 update, says he would recommend it with less enthusiasm today and mentions HTTP/3 with SDK-driven design as a possibly better compromise [@brandur2018graphql]. He himself admits that GraphQL is not "better enough" than REST (partial quote) [@brandur2018graphql].
- Typed schema and introspection. Brandur contrasts native introspection with OpenAPI, which is an added description that is often missing or inaccurate because it is not tied to the implementation [@brandur2018graphql]. Interpretation: that argument loses force in a framework like `modular_api`, where OpenAPI is generated from the code's own typed DTOs.
- Bessey values that GraphQL is self-documenting and typed, and proposes for teams that control their clients a REST with OpenAPI 3.0+ or a schema-first flow with TypeSpec [@bessey2024over]. Conditions he lists for that alternative: controlling all clients, three or fewer clients, a statically typed client language, and more than one language across server and clients [@bessey2024over].
- Round trips and over/under-fetching. Brandur mentions traversing the graph in a single request and cites Stripe's object expansion as the equivalent REST solution [@brandur2018graphql]. Bessey questions whether a single query beats parallel requests over HTTP/2 [@bessey2024over].
- Federation. WunderGraph (a vendor) claims that the main value of GraphQL is enabling federation and collaboration between teams, not performance or DX, and recommends tRPC for single-team monoliths and REST for public APIs [@wundergraph2024wrong]. Netflix reports federated GraphQL as the standard for more than 1000 engineers according to an InfoQ summary (read only via search) [@infoqnetflix]. Interpretation: federation is an organizational advantage for many teams; it does not apply to a single-person project with one backend.

**4.2 Costs**

- DoS surface. OWASP recommends limiting depth and amount, paginating, application-level timeouts, cost analysis (noting that it is complex and may not be necessary), GraphQL-aware rate limiting, batching and resource limits [@owaspgqlcheat]. The official documentation adds that counting requests is a poor measure of load because the client chooses the fields [@graphqlorgsecurity]. Bessey reports an introspection query of about 128 bytes that returned megabytes and took about 10 seconds [@bessey2024over]. Fact: the `modular_api` runtime already includes depth, complexity and limit caps, consistent with these guides (data from the user's context, not from the sources).
- Introspection. OWASP: disable it and GraphiQL in production or restrict them to roles, and consider turning off "did you mean" suggestions [@owaspgqlcheat]. The Foundation calls it "security through obscurity" (partial quote) and useful only within a broad strategy [@graphqlorgsecurity]. WSTG adds that disabling introspection is not enough if field suggestions remain active (read via search) [@owaspwstggql].
- Per-field authorization. OWASP requires checking authorization for each object requested by ID (BOLA), per field on read, and reviewing `node`/`nodes` fields [@owaspgqlcheat]. Bessey argues that per-field checks with context are a much larger task than per-endpoint checks in REST, and that per-item checks were "the largest source of performance problems" for his team (partial quote) [@bessey2024over]. The official guide recommends delegating authorization to the business logic layer [@graphqlorgbp].
- N+1. Bessey describes nested resolvers that repeat queries and the DataLoader pattern, and a second N+1 caused by authorization [@bessey2024over]. OWASP mentions DataLoader as a mitigation [@owaspgqlcheat]. Interpretation: in a runtime that compiles GraphQL to SQL (like that of `modular_api`) the classic N+1 is avoided by design, but the cost moves to the complexity of the SQL compiler (context data, not from sources).
- HTTP caching. Bessey claims that HTTP caching is rarely a problem in SaaS because of user-specific data [@bessey2024over]. WunderGraph accepts persisted queries over GET with edge caching as a solution [@wundergraph2024wrong]. Thoughtworks keeps caching and versioning as standard challenges [@thoughtworks2025radar].
- Error semantics and tooling. Bessey complains that errors are buried in the JSON and about friction with HTTP status codes [@bessey2024over]. Context fact: GraphQL commonly returns 200 with an array of errors (not verified against a primary source in this research).
- Coupling and logic in the transport. Bessey: in mature codebases, authorization, DataLoaders and custom connections bring business logic into the transport layer and force integration tests [@bessey2024over].
- Vendor concession. WunderGraph now considers that monolithic GraphQL is not worth the added complexity [@wundergraph2024wrong]. This is a claim against its own partial commercial interest, so it carries additional weight.

**4.3 Auto-generated GraphQL over tables versus use cases**

- OWASP API3:2023 defines as a risk exposing sensitive properties of an object or allowing them to be modified, and advises avoiding generic methods such as `to_json` and explicitly selecting the properties to return [@owaspapi2023bopla]. Interpretation: a table-derived schema is the extreme case of "return everything the model has" unless a metadata catalog restricts it, which is exactly what the `modular_api` metadata file does; the mitigation exists but is an allowlist that must be maintained.
- Hasura applies permissions per table, role and operation, with boolean row rules and column rules [@hasuradocs]. PostGraphile recommends RLS on all exposed tables because without RLS access is implicitly open (read via search) [@postgraphilesec]. Interpretation: both move authorization to the data level; in SQL Server, in regulated environments, the equivalent row policy requires additional design that the project's own runtime should provide.
- No independent, solid source directly criticizing "the DB schema as API contract" was found in this research. It is an inference from OWASP API3 and the coupling described by Bessey, not a documented finding (see Limitations).
- Business rules. Interpretation: a read-only SQL compiler does not execute domain invariants; it is only suitable for reads where the rule is expressed as a filter or visible column. A read that requires domain computation (available balance, derived state) belongs in a use case.

**4.4 Industry evidence 2023-2026**

- Postman 2025: REST 93 %, webhooks 50 %, WebSockets 35 %, GraphQL 33 % of respondents [@postman2025]. The 2023 edition gave 29 % for GraphQL (figure via search) [@postman2023]. Interpretation: GraphQL remains a stable and slightly growing minority; there is no sign of mass abandonment or of replacing REST. The sample is Postman users.
- Postman 2025 on agents: 24 % design APIs with agents in mind (13 % equally, 7 % primarily, 5 % in transition), 60 % primarily for humans, 16 % have not considered it; 51 % cite excessive or unauthorized agent calls as the main security concern; 10 % use MCP regularly [@postman2025].
- Bessey (2024) is the most cited essay against GraphQL; Willison summarizes it as a collection of known criticisms plus one new problem (read via search) [@willison2024]. Nuanced responses agree that the value lies in federation [@wundergraph2024wrong].
- tRPC and typed RPC alternatives: the comparisons found are low-quality blogs with unverifiable figures, so they are not used as evidence of adoption. Only the repeated thesis is recorded: tRPC infers TypeScript types and is limited to TypeScript, whereas REST and GraphQL remain the answer for public or multi-language APIs (synthesis of search results, not cited as a source).
- Large-scale federation (Netflix, Expedia, Airbnb) is documented by talks and blogs, some of them from vendors [@infoqnetflix]. The Gartner prediction relayed by Apollo is not used [@gartnerviaapollo].

**4.5 AI-agent angle**

- Anthropic guidance: consolidate tools around workflows instead of exposing loose list/read/create; do not wrap every API endpoint; prioritize token efficiency with pagination, filters and truncation; clear names; control of the response format [@anthropic2025tools]. Interpretation: this favors narrow, task-oriented tools over a generic query surface.
- MCP: tools are described with `inputSchema` and `outputSchema` in JSON Schema 2020-12 and behavior annotations (read-only, destructive, idempotent), with a separation between protocol errors and execution errors (read via search) [@mcpspec]. Interpretation: the native contract for agents is JSON Schema, which is also what OpenAPI 3.1 uses; a use case with typed DTOs maps almost directly to an MCP tool.
- Apollo offers an MCP Server that turns predefined GraphQL operations into tools ("the operation is the tool definition", partial quote), with variables hidden from the LLM [@apollo2025ops]. In practice this is the "narrow tool per task" model with GraphQL as the implementation mechanism, not the "agent that builds free-form queries" model. Apollo also offers introspection tools for dynamic exploration, and according to summaries recommends combining predefined operations for writes with introspection for reads (via search). The June 2025 article does not address security [@apollo2025ops].
- Context cost of introspection: Apollo admits that traditional introspection can consume significant portions of the context and proposes semantic search and minification, with figures (36 to 56 % fewer tokens implied; 5000-9500 versus 3200-5300 tokens) without methodology [@apollo2025schema]. A user reported tool definitions of 31 657 tokens with 8 operations and a schema of about 9000 lines [@apollocomm2025]. Interpretation: the context cost is real and acknowledged by the vendors themselves.
- ChilliCream: in an experiment with no published method, discovering the API cost 665 564 tokens with OpenAPI, 133 441 with a GraphQL schema and 59 067 with semantic introspection [@chillicream2026]. Interpretation: the size of the OpenAPI used and the task are unknown; the result says more about the size of the full OpenAPI document than about the protocol, and an OpenAPI filtered to the needed operations would change the comparison. Task success was not measured.
- WunderGraph argues that agents suffer more from over-fetching and that wrapping many REST endpoints as MCP tools reproduces a flat list, but provides no independent data [@wundergraph2026agents].
- Thoughtworks (Assess, November 2025): GraphQL as a uniform data-access layer for LLMs, a governed middle ground between REST and SQL, with the caveat that it depends on well-named schemas, increases DoS exposure and keeps the caching and versioning problems [@thoughtworks2025radar]. It is the most balanced source in the section, although it is still a radar position and not a measurement.
- Postman: 51 % concern about excessive agent calls [@postman2025]. Interpretation: an agent that composes free-form queries over a broad schema amplifies precisely the risk of expensive queries that OWASP describes [@owaspgqlcheat].

### Stage 5 - Synthesis and Limits

**Agreements between sources**
- GraphQL provides a typed contract, introspection and per-field evolution; Bessey's criticisms and the defenses by Brandur and WunderGraph agree on these facts and differ on their weight [@bessey2024over; @brandur2018graphql; @wundergraph2024wrong].
- The security costs (depth, cost, per-field authorization, introspection) are in the official guide and in OWASP, not only in critics [@graphqlorgsecurity; @owaspgqlcheat].
- Even vendors acknowledge the context cost of introspection for agents and propose mitigations [@apollo2025schema; @chillicream2026].
- Federation as the central value for large organizations: agreement between a vendor and a balanced critic [@wundergraph2024wrong; @bessey2024over].

**Conflicts**
- Agents: GraphQL vendors claim a token and navigation advantage [@wundergraph2026agents; @apollo2025ops]; Anthropic recommends consolidated per-task tools and not wrapping whole APIs [@anthropic2025tools]. They are not contradictory if GraphQL is used only as the implementation of predefined operations.
- OpenAPI versus GraphQL as the contract: Brandur considers it more reliable in GraphQL [@brandur2018graphql]; Bessey considers OpenAPI and TypeSpec sufficient when the clients are controlled [@bessey2024over].

**Conclusions and confidence**

| # | Conclusion | Confidence |
|---|---|---|
| C1 | The advantage "the frontend evolves reads without touching the backend" depends on the human cost of creating endpoints; with agents, that writing cost disappears, and what remains is the cost of reviewing, testing, versioning and maintaining each endpoint. The advantage is greatly weakened but not to zero. | Medium (reasoned inference; no source measures this effect directly) |
| C2 | The advantages of typed contract and introspection are reproducible with OpenAPI generated from DTOs plus codegen, which is what `modular_api` already offers. | Medium-high (Bessey, framework structure; Brandur disagrees with an argument about OpenAPI accuracy, which does not apply if it is generated from the code) |
| C3 | The security and operational costs of GraphQL do not depend on who writes the code and do not go down with AI. | High (OWASP, graphql.org) |
| C4 | GraphQL auto-generated from tables exposes the physical model as the contract and shifts authorization to rows and columns; it is defensible only with an explicit list of published fields and a row policy. | Medium (OWASP API3 and Hasura/PostGraphile documentation; no direct source on "DB schema as contract") |
| C5 | GraphQL remains a stable minority (approx. 30 % of Postman users) with no sign of replacing REST; its most defended value is federation across many teams. | Medium (Postman is a biased sample; federation only via vendor and InfoQ via search) |
| C6 | For agents, the documented best practice is narrow per-task tools; GraphQL can be their implementation (persisted operations), but a free-form schema with introspection costs context and widens the risk. | Medium-low (the only primary guidance is from Anthropic; the rest is from vendors without methodology) |
| C7 | OpenAPI already gives an agent a sufficient contract if filtered to the relevant operations; the token experiment in favor of GraphQL does not control for that filtering. | Low-medium |
| C8 | Current demand for the GraphQL runtime is minimal, and the observed use was limited to a few reads at the expense of a hand-written catalog, a T-SQL to PostgreSQL translation and type adjustments. Its maintenance cost today is almost entirely opportunity cost. | Medium (maintainer data) |

**Uncertainties**: the real effect of AI agents on endpoint economics; independent empirical comparison of GraphQL and OpenAPI for agents; adoption of tRPC and typed RPC; row-level authorization practice in SQL Server in regulated environments.

## Discussion

> **Maintainer decision (2026-11-28).** The GraphQL runtime is neither frozen nor closed: it remains **experimental**, with occasional work. It already works as a plugin, so it can be extracted into a separate package without changes in the core. The recommendations of this report are read as criteria for prioritizing that work, not as a decision to abandon it. See also `2026-11-graphql-community-ai-agents.md`.


**On frontend autonomy.** The classic argument was that a frontend read change should not wait for a backend sprint. When an agent creates a REST use case in minutes, the wait disappears and the argument becomes a discussion about quality: each new endpoint is surface to review, authorize and maintain. Here GraphQL does reduce the number of surfaces, but in exchange it moves the cost to a single large point (the query engine) whose risks are well documented [@owaspgqlcheat; @graphqlorgsecurity]. For a project maintained by a single person, whose users already work with use cases and hand-written SQL, that transfer does not pay for itself.

**On "order and structure".** That benefit exists, but `modular_api` already obtains it with typed input and output DTOs and automatic OpenAPI. It is consistent with the way out that Bessey proposes when clients are controlled [@bessey2024over].

**On agents as consumers.** It is the new and most interesting argument, but also the worst supported. Vendors promote it [@wundergraph2026agents; @apollo2025schema; @chillicream2026]. Anthropic's engineering guidance asks for per-task tools with bounded responses [@anthropic2025tools], and the way Apollo serves agents responsibly (predefined operations exposed as tools) is in essence a named use case with typed inputs [@apollo2025ops]. That is what `modular_api` already produces. An agent that uses the free-form schema adds the risk of expensive queries, and Postman shows that the main concern about agents is excessive consumption [@postman2025]. A possible differential benefit of GraphQL would be exploratory reading over relational data that cannot be foreseen; even there Thoughtworks places the practice in "Assess" and lists DoS and well-named schemas as conditions [@thoughtworks2025radar].

**On auto-generation from the database.** The catalog with a metadata file that chooses tables, columns and relations is the right mitigation against API3:2023 [@owaspapi2023bopla]. Even so, the public contract remains the renamed physical model; any physical schema change becomes a contract change, and domain rules are not executed. In regulated environments, this calls for row-level authorization and auditing that the runtime should demonstrate before having a real consumer. This is an inference, not a documented finding.

**Opportunity cost.** Maintaining two SQL compilers (SQL Server and PostgreSQL) and three language implementations (Dart, TypeScript, Python) of a runtime with no active consumers is the most concrete cost the evidence allows pointing at, even though with agents the cost of writing that code is low; the cost of verifying it and answering for its security is not.

## Conclusion

**Recommendation: freeze the GraphQL runtime in the core (no new investment) and prepare its extraction into an optional package, without removing it yet.**

Justification: (a) the advantage that motivated GraphQL, frontend autonomy, is heavily eroded by agents (C1); (b) what remains (typing, introspection) is already covered by the generated OpenAPI (C2); (c) the security costs persist (C3) and are especially delicate in regulated environments; (d) current demand is minimal (C8); (e) removing it discards a cheap-to-keep option and the work already done (including the recently added PostgreSQL compiler).

Suggested concrete steps:
1. Freeze: no new features or new dialects; security fixes only; keep introspection off by default and the current caps.
2. Isolate: ensure the runtime is not a dependency of the use-case core (it is already optional), documenting it as experimental. If separating it into a package is cheap, do it in the next major version change.
3. Use the freed effort on what does serve agents: export use cases as MCP tools from the DTOs (JSON Schema), with read-only or destructive annotations and bounded, paginated responses [@anthropic2025tools; @mcpspec].

**Criteria that would change the decision**
- In favor of investing again (or keeping it in the core): a real consumer with many ad hoc reads over a stable relational model, that changes faster than new use cases can be reviewed; or a client that requires a flexible query layer over an already published model; or several consuming teams where federation or a single graph is worth the coordination.
- In favor of extracting: appearance of a second ecosystem of consumers that wants the runtime without the rest of the framework, or a measurable CI/maintenance cost.
- In favor of removing: 12 months without a consumer and a security or maintenance gap that cannot be justified; or an audit that objects to the surface.
- External evidence that would make the agent conclusion be revised: an independent benchmark, with measured task and success rate, where GraphQL with free-form operations outperforms per-task tools or filtered OpenAPI.

## Limitations

- Several sources were verified only through search-result summaries and not by reading the page: OWASP WSTG, Willison, the 2023 Postman edition (29 %), PostGraphile, InfoQ/Netflix, the MCP specification, the Apollo community thread, the Gartner figure (which is discarded) and the context of "GraphQL Is Dead".
- The CEUR-WS Vol-4260 paper07 PDF could not be read (unreadable binary content after retrieval); it was not used. The text of "Why, After Eight Years, I Still Like GraphQL Sometimes" could not be retrieved, only its title in a list. Bessey's original page was retrieved, but the first attempt via search relied on mirrors.
- No State of JS data or surveys on tRPC or typed RPC were obtained; the comparisons found were of low quality and were discarded. The alternatives section (tRPC, codegen) is thinly supported.
- No independent source was located that specifically criticizes exposing the physical database schema as the contract (section 4.3 is partly inference).
- Claims about "200 with errors" and HTTP semantics come from Bessey's essay and general knowledge, without a specific primary source retrieved.
- Almost all the evidence on agents comes from vendors with a commercial interest and without reproducible methodology; none measures task success. The ChilliCream experiment does not declare model, task or number of runs.
- Postman uses a self-selected sample of its users; it does not represent the industry.
- The effects on maintenance cost in the project's own repository were not measured; the recommendation is based on the context stated by the maintainer.
- The research date (2026-11-28) and the pace of the topic imply that the MCP guidance and the cited products may have changed.

## References

```bibtex
@misc{owaspgqlcheat,
  title = {GraphQL Cheat Sheet},
  author = {{OWASP Cheat Sheet Series}},
  note = {Accessed: 2026-11-28},
  url = {https://cheatsheetseries.owasp.org/cheatsheets/GraphQL_Cheat_Sheet.html}
}

@misc{owaspwstggql,
  title = {Testing GraphQL, Web Security Testing Guide},
  author = {{OWASP}},
  note = {Accessed: 2026-11-28. Read via search-result summary only},
  url = {https://owasp.org/www-project-web-security-testing-guide/latest/4-Web_Application_Security_Testing/12-API_Testing/99-Testing_GraphQL}
}

@misc{owaspapi2023bopla,
  title = {API3:2023 Broken Object Property Level Authorization, OWASP API Security Top 10},
  author = {{OWASP API Security Project}},
  year = {2023},
  note = {Accessed: 2026-11-28},
  url = {https://api-security.owasp.org/editions/2023/en/0xa3-broken-object-property-level-authorization/}
}

@misc{graphqlorgsecurity,
  title = {GraphQL Security},
  author = {{GraphQL Foundation}},
  note = {Accessed: 2026-11-28},
  url = {https://graphql.org/learn/security/}
}

@misc{graphqlorgbp,
  title = {GraphQL Best Practices (index page)},
  author = {{GraphQL Foundation}},
  note = {Accessed: 2026-11-28},
  url = {https://graphql.org/learn/best-practices/}
}

@article{bessey2024over,
  author = {Bessey, Matt},
  title = {Why, after 6 years, I'm over GraphQL},
  year = {2024},
  url = {https://bessey.dev/blog/2024/05/24/why-im-over-graphql/}
}

@misc{willison2024,
  title = {Link blog: Why, after 6 years, I'm over GraphQL},
  author = {Willison, Simon},
  year = {2024},
  note = {Accessed: 2026-11-28. Read via search-result summary only},
  url = {https://simonwillison.net/2024/May/30/why-after-6-years-im-over-graphql/}
}

@article{wundergraph2024wrong,
  author = {Neuse, Jens},
  title = {I was wrong about GraphQL},
  year = {2024},
  note = {Published 2024-12-03, updated 2026-05-26. Vendor (WunderGraph)},
  url = {https://wundergraph.com/blog/six-year-graphql-recap}
}

@article{brandur2018graphql,
  author = {Leach, Brandur},
  title = {Why GraphQL (with 2025 update)},
  year = {2018},
  note = {Updated 2025-08-03},
  url = {https://brandur.org/graphql}
}

@misc{postman2025,
  title = {2025 State of the API Report},
  author = {{Postman}},
  year = {2025},
  note = {Accessed: 2026-11-28},
  url = {https://www.postman.com/state-of-api/2025/}
}

@misc{postman2023,
  title = {State of the API Report 2023},
  author = {{Postman}},
  year = {2023},
  note = {Accessed: 2026-11-28. GraphQL 29 percent figure read via search-result summary only},
  url = {https://www.postman.com/state-of-api/}
}

@article{anthropic2025tools,
  author = {Aizawa, Ken and others},
  title = {Writing effective tools for agents -- with agents},
  year = {2025},
  note = {Anthropic Engineering, 2025-09-11},
  url = {https://www.anthropic.com/engineering/writing-tools-for-agents}
}

@misc{mcpspec,
  title = {Model Context Protocol Specification: Tools},
  author = {{Model Context Protocol}},
  year = {2025},
  note = {Accessed: 2026-11-28. Read via search-result summary only},
  url = {https://modelcontextprotocol.io/specification/latest/server/tools}
}

@article{apollo2025ops,
  author = {Hawkins, Matt},
  title = {Every Token Counts: Building Efficient AI Agents with GraphQL and Apollo MCP Server},
  year = {2025},
  note = {Apollo GraphQL blog, 2025-06-24. Vendor},
  url = {https://www.apollographql.com/blog/building-efficient-ai-agents-with-graphql-and-apollo-mcp-server}
}

@article{apollo2025schema,
  author = {Seo, Dale},
  title = {Smart Schema Discovery: How Apollo MCP Server Maximizes AI Context Efficiency},
  year = {2025},
  note = {Apollo GraphQL blog, 2025-09-17. Vendor},
  url = {https://www.apollographql.com/blog/smart-schema-discovery-how-apollo-mcp-server-maximizes-ai-context-efficiency}
}

@misc{apollocomm2025,
  title = {Large Tool Contexts from Apollo MCP Server?},
  author = {{Apollo community forum user}},
  note = {Accessed: 2026-11-28. Read via search-result summary only},
  url = {https://community.apollographql.com/t/large-tool-contexts-from-apollo-mcp-server/9354}
}

@article{chillicream2026,
  author = {Senn, Pascal},
  title = {Semantic Introspection},
  year = {2026},
  note = {ChilliCream blog, 2026-04-22. Vendor; experiment without published method},
  url = {https://chillicream.com/blog/2026/04/22/semantic-introspection}
}

@article{wundergraph2026agents,
  author = {Neuse, Jens},
  title = {GraphQL Is the API Layer AI Agents Actually Need},
  year = {2026},
  note = {WunderGraph blog, 2026-03-20, updated 2026-09-18. Vendor},
  url = {https://wundergraph.com/blog/graphql-api-layer-for-ai-agents}
}

@misc{thoughtworks2025radar,
  title = {GraphQL as data access pattern for LLMs},
  author = {{Thoughtworks}},
  year = {2025},
  note = {Technology Radar, ring Assess, 2025-11-05},
  url = {https://www.thoughtworks.com/radar/techniques/graphql-as-data-access-pattern-for-llms}
}

@misc{hasuradocs,
  title = {Hasura GraphQL permissions},
  author = {{Hasura}},
  note = {Accessed: 2026-11-28. Vendor documentation},
  url = {https://hasura.io/docs/2.0/auth/authorization/permissions/}
}

@misc{postgraphilesec,
  title = {PostGraphile security and best practices},
  author = {{Graphile}},
  note = {Accessed: 2026-11-28. Vendor documentation, read via search-result summary only},
  url = {https://postgraphile.org/postgraphile/5/security}
}

@misc{infoqnetflix,
  title = {Federated GraphQL platform at Netflix},
  author = {{InfoQ}},
  note = {Accessed: 2026-11-28. Read via search-result summary only},
  url = {https://www.infoq.com/articles/federated-GraphQL-platform-Netflix}
}

@misc{gartnerviaapollo,
  title = {Gartner prediction on GraphQL federation (30 percent by 2027), as relayed on the Apollo site},
  author = {{Apollo GraphQL}},
  note = {Accessed: 2026-11-28. Second-hand vendor claim; original report not found; not used as evidence},
  url = {https://apollographql.com/}
}
```
