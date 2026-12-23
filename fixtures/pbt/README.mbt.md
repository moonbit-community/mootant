# mootant_pbt_fixture

Fixture module exercising mootant's kill attribution: properties,
snapshot tests, plain assertions and this doc test.

```mbt check
test {
  inspect(@mootant_pbt_fixture.clamp(5, 0, 10), content="5")
}
```
